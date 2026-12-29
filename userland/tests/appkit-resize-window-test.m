/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-appkit-resize-window-test: resizing windows by their edges on a headless
 * window server (docs/design/WINDOWSERVER.md, "Resizing"): each edge and corner from
 * outside the frame and from inside, the limits, the proportions and the steps, Option
 * and Shift, what the app hears, a delegate that chooses the size, a background window,
 * a modal window in front, and an app that is too busy to answer. Finch-only: compare
 * with the .expected file.
 *
 *   finch-appkit-resize-window-test SERVER [folder for the pictures]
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
FWSWindowInfo *FWSCopyWindowList(uint32_t *count);
bool FWSGetInputState(FWSInputState *st);

static NSString *folder;
static NSMutableArray<dispatch_block_t> *steps;
static NSUInteger next_step;
static double event_time;
static BOOL quiet;

static void
show(const char *what, NSWindow *w)
{
    NSRect f = w.frame;
    printf("%s: %g,%g %gx%g\n", what, f.origin.x, f.origin.y, f.size.width, f.size.height);
}

/* What the window server has on the screen for a window. */
static NSRect
on_screen(NSWindow *w)
{
    uint32_t n = 0;
    NSRect r = NSZeroRect;
    FWSWindowInfo *list = FWSCopyWindowList(&n);
    for (uint32_t i = 0; i < n; i++)
        if (list[i].window == (uint32_t)w.windowNumber)
            r = NSMakeRect(list[i].frame.x, 600 - list[i].frame.y - list[i].frame.height, list[i].frame.width, list[i].frame.height);
    free(list);
    return r;
}

static void
post(uint32_t type, double x, double y, uint64_t modifiers)
{
    FWSEvent e = {.type = type, .screen_x = x, .screen_y = 600 - y, .modifiers = modifiers, .timestamp = event_time};
    FWSPostEvent(&e);
    FWSInputState st;
    FWSGetInputState(&st);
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

/* The colour of the screen at a point (y up), as RRGGBB. */
static uint32_t
colour(double x, double y)
{
    CGImageRef im = FWSCopyScreenImage();
    CFDataRef data = CGDataProviderCopyData(CGImageGetDataProvider(im));
    const uint8_t *p = CFDataGetBytePtr(data) + (size_t)((600 - y) * 2) * CGImageGetBytesPerRow(im) + (size_t)(x * 2) * 4;
    uint32_t c = (uint32_t)p[2] << 16 | (uint32_t)p[1] << 8 | p[0];
    CFRelease(data);
    CGImageRelease(im);
    return c;
}

static void
step(dispatch_block_t b)
{
    [steps addObject:[b copy]];
}

static void
run_steps(void)
{
    next_step = 0;
    double pause = getenv("FINCH_TEST_TICK") ? atof(getenv("FINCH_TEST_TICK")) : 0.08;
    NSTimer *t = [NSTimer timerWithTimeInterval:pause repeats:YES block:^(NSTimer *x) {
      event_time += 0.6; /* (no double clicks here) */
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

/* Press at a point, go by (dx, dy), let go, and say what became of the window. */
static void
drag(NSWindow *w, const char *what, double x, double y, double dx, double dy, uint64_t modifiers)
{
    step(^{ post(FWS_EVENT_MOUSE_MOVED, x, y, 0); });
    step(^{ post(FWS_EVENT_LEFT_DOWN, x, y, modifiers); });
    step(^{ post(FWS_EVENT_LEFT_DRAGGED, x + dx / 2, y + dy / 2, modifiers); });
    step(^{ post(FWS_EVENT_LEFT_DRAGGED, x + dx, y + dy, modifiers); });
    step(^{ post(FWS_EVENT_LEFT_UP, x + dx, y + dy, modifiers); });
    step(^{});
    step(^{ show(what, w); });
    run_steps();
}

@interface Told : NSView
@end
@implementation Told
- (void)viewWillStartLiveResize
{
    [super viewWillStartLiveResize];
    if (!quiet)
        printf("view: will start, live %d\n", self.inLiveResize);
}
- (void)viewDidEndLiveResize
{
    [super viewDidEndLiveResize];
    if (!quiet)
        printf("view: did end, live %d\n", self.inLiveResize);
}
- (void)mouseDown:(NSEvent *)e { printf("view: mouse down\n"); }
- (void)drawRect:(NSRect)r
{
    [[NSColor colorWithSRGBRed:0.2 green:0.4 blue:0.8 alpha:1] set];
    NSRectFill(self.bounds);
}
@end

@interface Sizes : NSObject <NSWindowDelegate>
@property BOOL squares;
@end
@implementation Sizes
- (NSSize)windowWillResize:(NSWindow *)w toSize:(NSSize)size
{
    if (!quiet)
        printf("delegate: %gx%g, live %d\n", size.width, size.height, w.inLiveResize);
    return self.squares ? NSMakeSize(size.width, size.width) : size;
}
- (void)windowWillStartLiveResize:(NSNotification *)n { printf("delegate: will start, live %d\n", [n.object inLiveResize]); }
- (void)windowDidEndLiveResize:(NSNotification *)n { printf("delegate: did end, live %d\n", [n.object inLiveResize]); }
- (void)windowDidResize:(NSNotification *)n
{
    NSSize s = [n.object frame].size;
    if (!quiet)
        printf("delegate: did resize to %gx%g\n", s.width, s.height);
}
@end

static NSWindow *
window(NSString *title, NSRect r, NSWindowStyleMask more)
{
    NSWindow *w = [[NSWindow alloc] initWithContentRect:r styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | more
                                                backing:NSBackingStoreBuffered defer:NO];
    w.releasedWhenClosed = NO;
    w.title = title;
    w.contentView = [Told new];
    [w setFrame:r display:NO];
    [w makeKeyAndOrderFront:nil];
    return w;
}

int
main(int argc, char **argv)
{
    if (argc < 2)
        return 2;
    setenv("FINCH_THEME", "Fieldwork", 1);
    event_time = NSProcessInfo.processInfo.systemUptime - 3600;
    setvbuf(stdout, NULL, _IOLBF, 0);
    char sock[64];
    snprintf(sock, sizeof sock, "/tmp/finch-rsz-test.%d", getpid());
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
        const NSRect home = NSMakeRect(300, 200, 200, 160);
        NSWindow *w = window(@"Sizes", home, NSWindowStyleMaskResizable);
        void (^again)(void) = ^{ [w setFrame:home display:YES]; };

        printf("-- what the app hears\n");
        Sizes *d = [Sizes new];
        w.delegate = d;
        drag(w, "right edge", 502, 280, 40, 0, 0);
        w.delegate = nil;
        quiet = YES;

        printf("-- edges and corners\n");
        again(); drag(w, "right, from inside", 498, 280, 40, 7, 0);
        again(); drag(w, "right, from three outside", 503, 280, 40, 7, 0);
        again(); drag(w, "left", 298, 280, 40, 7, 0);
        again(); drag(w, "top", 400, 362, 9, 20, 0);
        again(); drag(w, "bottom", 400, 198, 9, 20, 0);
        again(); drag(w, "top left", 299, 361, -30, 20, 0);
        again(); drag(w, "top right", 501, 361, 30, 20, 0);
        again(); drag(w, "bottom left", 299, 199, -30, -20, 0);
        again(); drag(w, "bottom right", 501, 199, 30, -20, 0);
        again(); drag(w, "six outside: nothing", 506, 280, 40, 0, 0);
        printf("-- a press inside is the view's\n");
        again(); drag(w, "inside", 480, 280, 40, 0, 0);

        printf("-- limits\n");
        w.minSize = NSMakeSize(150, 120), w.maxSize = NSMakeSize(260, 210);
        again(); drag(w, "least", 501, 199, -300, 300, 0);
        again(); drag(w, "most", 501, 199, 300, -300, 0);
        again(); drag(w, "least from the left", 299, 280, 300, 0, 0);
        w.minSize = NSMakeSize(0, 0), w.maxSize = NSMakeSize(FLT_MAX, FLT_MAX);
        again(); drag(w, "no narrower than its buttons", 501, 280, -300, 0, 0);
        again(); drag(w, "not under the menu bar", 400, 361, 0, 400, 0);
        printf("workbench's top: %g\n", NSMaxY(NSScreen.mainScreen.visibleFrame));

        printf("-- proportions and steps\n");
        w.aspectRatio = NSMakeSize(5, 4);
        again(); drag(w, "5 to 4, by the right", 501, 280, 50, 0, 0);
        again(); drag(w, "5 to 4, by the bottom", 400, 199, 0, -40, 0);
        w.contentAspectRatio = NSMakeSize(1, 1);
        again(); drag(w, "content 1 to 1", 501, 280, 40, 0, 0);
        w.resizeIncrements = NSMakeSize(16, 25);
        again(); drag(w, "steps", 501, 199, 40, -60, 0);
        w.resizeIncrements = NSMakeSize(1, 1);
        again(); drag(w, "Option: the other edge as well", 501, 280, 20, 0, NSEventModifierFlagOption);
        again(); drag(w, "Shift: its proportions", 501, 280, 50, 0, NSEventModifierFlagShift);

        printf("-- the delegate's size\n");
        d.squares = YES;
        w.delegate = d;
        again(); drag(w, "square, by the left", 299, 280, -30, 0, 0);
        w.delegate = nil;

        printf("-- not resizable\n");
        w.styleMask &= ~NSWindowStyleMaskResizable;
        again(); drag(w, "right", 501, 280, 40, 0, 0);
        w.styleMask |= NSWindowStyleMaskResizable;

        printf("-- a window behind another\n");
        again();
        NSWindow *front = window(@"Front", NSMakeRect(20, 60, 120, 100), 0);
        printf("key: %s\n", NSApp.keyWindow.title.UTF8String);
        drag(w, "behind", 501, 280, 40, 0, NSEventModifierFlagCommand);
        printf("key: %s\n", NSApp.keyWindow.title.UTF8String);
        again(); drag(w, "behind", 501, 280, 40, 0, 0);
        printf("key: %s\n", NSApp.keyWindow.title.UTF8String);

        printf("-- the pointer over the edges\n");
        again();
        FWSInputState st;
        step(^{ post(FWS_EVENT_MOUSE_MOVED, 502, 280, 0); });
        step(^{
          /* the arrow is black beside its hot spot, below it; the edge's pointer is black across it */
          printf("across %06x below %06x\n", colour(497, 280), colour(504, 270));
          picture(@"2026-12-28-resize-pointer.png");
        });
        run_steps();
        (void)st;

        printf("-- an app that doesn't answer\n");
        step(^{ post(FWS_EVENT_LEFT_DOWN, 502, 280, 0); });
        step(^{});
        step(^{
          /* (nothing runs here but this: the main thread is taken) */
          post(FWS_EVENT_LEFT_DRAGGED, 532, 280, 0);
          post(FWS_EVENT_LEFT_DRAGGED, 602, 280, 0);
          usleep(250000);
          show("the app's", w);
          NSRect r = on_screen(w);
          printf("the screen's: %g,%g %gx%g\n", r.origin.x, r.origin.y, r.size.width, r.size.height);
          printf("the new part %s the old\n", colour(580, 280) == colour(450, 280) ? "is as" : "isn't as");
          post(FWS_EVENT_LEFT_DRAGGED, 622, 280, 0);
          r = on_screen(w);
          printf("and on: %gx%g\n", r.size.width, r.size.height);
          picture(@"2026-12-28-resize-busy.png");
        });
        step(^{});
        step(^{ show("then", w); });
        step(^{ post(FWS_EVENT_LEFT_UP, 612, 280, 0); });
        step(^{});
        step(^{
          show("let go", w);
          NSRect r = on_screen(w);
          printf("the screen's: %gx%g, live %d\n", r.size.width, r.size.height, w.inLiveResize);
        });
        run_steps();

        printf("-- a modal window in front\n");
        again();
        step(^{
          step(^{ post(FWS_EVENT_LEFT_DOWN, 502, 280, 0); });
          step(^{ post(FWS_EVENT_LEFT_DRAGGED, 542, 280, 0); });
          step(^{ post(FWS_EVENT_LEFT_UP, 542, 280, 0); });
          step(^{});
          step(^{ [NSApp stopModal]; });
          /* (not in this timer's own call: it wouldn't fire again until that is over) */
          dispatch_async(dispatch_get_main_queue(), ^{ [NSApp runModalForWindow:front]; });
        });
        step(^{ show("blocked", w); });
        run_steps();
        show("after", w);
        [front orderOut:nil];
        drag(w, "free again", 502, 280, 40, 0, 0);
    }
    kill(server, SIGTERM);
    waitpid(server, NULL, 0);
    unlink(sock);
    return 0;
}
