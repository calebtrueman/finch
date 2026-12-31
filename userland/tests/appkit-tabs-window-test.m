/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-appkit-tabs-window-test: an app's windows as tabs, by the pointer and the keys, on a headless window
 * server: moved along their row, pulled out into a window, dropped into another window's row; what AppKit puts in
 * the app's menus for them (as macOS's, but for Show All Tabs); and windows that become tabs by themselves.
 * Finch-only: compare with the .expected file.
 *
 *   finch-appkit-tabs-window-test SERVER [folder for the pictures]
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


@interface NSMenu (Finch)
- (void)_finchPrepareToOpen;
@end

@interface App : NSObject
@end
@implementation App
- (void)newWindowForTab:(id)sender { printf("a new tab is asked for\n"); }
@end

static NSMenu *file_menu, *view_menu, *window_menu;

static void
menus(const char *when)
{
    printf("%s\n", when);
    for (NSMenu *m in @[ file_menu, view_menu, window_menu ]) {
        [m _finchPrepareToOpen];
        printf("  %s:", m.title.UTF8String);
        for (NSMenuItem *i in m.itemArray)
            if (i.isSeparatorItem)
                printf(" |");
            else
                printf(" %s%s%s%s", i.state == NSControlStateValueOn ? "*" : "", i.isAlternate ? "/" : "", i.title.UTF8String, i.isEnabled ? "," : " (off),");
        printf("\n");
    }
}

static NSWindow *
window(NSString *title, double x, double y)
{
    NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(x, y, 320, 160)
                                              styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable
                                                backing:NSBackingStoreBuffered defer:NO];
    w.releasedWhenClosed = NO;
    w.title = title;
    w.tabbingIdentifier = @"trees";
    [w makeKeyAndOrderFront:nil];
    return w;
}

static void
show(const char *what, NSArray<NSWindow *> *windows)
{
    printf("%s:", what);
    NSMutableSet *seen = [NSMutableSet set];
    for (NSWindow *w in windows) {
        if (!w.isVisible || [seen containsObject:w])
            continue;
        NSRect f = w.frame;
        printf(" [");
        for (NSWindow *t in w.tabbedWindows ?: @[ w ]) {
            printf("%s%s%s", t == (w.tabbedWindows ?: @[ w ])[0] ? "" : " ", t == w && w.tabbedWindows ? "*" : "", t.title.UTF8String);
            [seen addObject:t];
        }
        printf("%s %g,%g]", w.isKeyWindow ? " key" : "", f.origin.x, NSMaxY(f));
    }
    printf("\n");
}

/* The middle of a tab: the row is under the title bar. */
static NSPoint
tab(NSWindow *w, NSUInteger i)
{
    NSUInteger n = w.tabbedWindows.count;
    double wide = MIN(220, floor((w.frame.size.width - 28) / MAX(n, 1)));
    return NSMakePoint(NSMinX(w.frame) + (i + 0.5) * wide, NSMaxY(w.frame) - (NSHeight(w.frame) - w.contentView.frame.size.height) + 14);
}

static void
press(unichar c, unsigned short code, uint64_t modifiers)
{
    for (int up = 0; up < 2; up++) {
        FWSEvent e = {.type = up ? FWS_EVENT_KEY_UP : FWS_EVENT_KEY_DOWN, .key_code = code, .modifiers = modifiers, .timestamp = event_time};
        e.characters[0] = e.unmodified[0] = c;
        e.length = 1;
        FWSPostEvent(&e);
    }
    arrived();
}

static NSPoint from;

static void
hold(NSPoint (^at)(void))
{
    step(^{ from = at(); post(FWS_EVENT_MOUSE_MOVED, from.x, from.y, 0); });
    step(^{ post(FWS_EVENT_LEFT_DOWN, from.x, from.y, 0); });
}

static void
pull(NSPoint (^to)(void))
{
    for (int i = 1; i <= 4; i++)
        step(^{
            static NSPoint end;
            if (i == 1)
                end = to();
            post(FWS_EVENT_LEFT_DRAGGED, from.x + (end.x - from.x) * i / 4, from.y + (end.y - from.y) * i / 4, 0);
            if (i == 4)
                from = end;
        });
}

static void
let_go(void)
{
    step(^{ post(FWS_EVENT_LEFT_UP, from.x, from.y, 0); });
    step(^{});
}

int
main(int argc, char **argv)
{
    if (argc < 2)
        return 2;
    setenv("FINCH_THEME", "Fieldwork", 1);
    event_time = NSProcessInfo.processInfo.systemUptime;
    setvbuf(stdout, NULL, _IOLBF, 0);
    char sock[64];
    snprintf(sock, sizeof sock, "/tmp/finch-tabs-test.%d", getpid());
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
        FWSSetCursorVisible(false);
        App *app = [App new];
        NSMenu *bar = [NSMenu new];
        [bar addItemWithTitle:@"Trees" action:nil keyEquivalent:@""].submenu = [NSMenu new];
        NSMenu *(^menu)(NSString *) = ^NSMenu *(NSString *t) {
            NSMenu *m = [[NSMenu alloc] initWithTitle:t];
            [bar addItemWithTitle:t action:nil keyEquivalent:@""].submenu = m;
            return m;
        };
        file_menu = menu(@"File");
        [file_menu addItemWithTitle:@"Open" action:@selector(open:) keyEquivalent:@"o"];
        [file_menu addItemWithTitle:@"Close" action:@selector(performClose:) keyEquivalent:@"w"];
        view_menu = menu(@"View");
        [view_menu addItemWithTitle:@"Zoom In" action:@selector(zoomIn:) keyEquivalent:@"+"];
        window_menu = menu(@"Window");
        [window_menu addItemWithTitle:@"Minimize" action:@selector(performMiniaturize:) keyEquivalent:@"m"];
        NSApp.mainMenu = bar;
        NSApp.windowsMenu = window_menu;
        NSApp.delegate = (id)app;
        [NSApp finishLaunching];
        FWSActivateApplication(getpid());
        menus("-- before any window");

        NSWindow *b = window(@"Birch", 60, 330), *a = window(@"Ash", 80, 300), *c = window(@"Cedar", 420, 60);
        NSArray *all = @[ a, b, c ];
        step(^{ menus("-- three windows"); });
        run_steps();

        printf("-- tabs\n");
        [b addTabbedWindow:a ordered:NSWindowAbove];
        [a addTabbedWindow:window(@"Dogwood", 0, 0) ordered:NSWindowAbove];
        NSWindow *d = a.tabbedWindows.lastObject;
        all = @[ a, b, c, d ];
        step(^{ show("three of four are tabs", all); });
        step(^{ menus("the menus"); picture(@"2026-12-28-fieldwork-tabs.png"); });
        step(^{ press('\t', 48, NSEventModifierFlagControl); });
        step(^{ show("Control-Tab", all); });
        step(^{ press(0x19, 48, NSEventModifierFlagControl | NSEventModifierFlagShift); });
        step(^{ show("Control-Shift-Tab", all); });

        /* along the row */
        hold(^{ return tab(d, 0); });
        step(^{ show("a press chooses", all); });
        pull(^{ return NSMakePoint(tab(b, 1).x + 20, tab(b, 1).y); });
        step(^{ picture(@"2026-12-28-fieldwork-tabs-dragged.png"); });
        let_go();
        step(^{ show("dragged along the row", all); });

        /* out of it */
        hold(^{ return tab(b, 1); });
        pull(^{ return NSMakePoint(tab(b, 1).x + 60, tab(b, 1).y - 150); });
        step(^{ picture(@"2026-12-28-fieldwork-tabs-out.png"); show("pulled out", all); });
        let_go();
        step(^{ show("let go", all); });

        /* into the row again, at its beginning */
        hold(^{ return NSMakePoint(NSMidX(b.frame), NSMaxY(b.frame) - 10); });
        let_go();
        step(^{ [b toggleTabBar:nil]; });
        hold(^{ return tab(b, 0); });
        pull(^{ return NSMakePoint(tab(a, 0).x - 40, tab(a, 0).y); });
        step(^{ show("over another window's row", all); });
        let_go();

        /* Escape */
        hold(^{ return tab(b, 0); });
        pull(^{ return NSMakePoint(tab(b, 0).x + 90, tab(b, 0).y - 120); });
        step(^{ show("pulled out", all); });
        step(^{ press(27, 53, 0); });
        step(^{ show("Escape puts it back", all); });
        let_go();
        run_steps();

        printf("-- commands\n");
        step(^{ [NSApp sendAction:@selector(moveTabToNewWindow:) to:nil from:nil]; });
        step(^{ show("Move Tab to New Window", all); });
        step(^{ [NSApp sendAction:@selector(mergeAllWindows:) to:nil from:nil]; });
        step(^{ show("Merge All Windows", all); menus("the menus"); });
        step(^{ press('w', 13, NSEventModifierFlagCommand); });
        step(^{ show("Command-W closes a tab", all); });
        step(^{ press('w', 13, NSEventModifierFlagCommand | NSEventModifierFlagOption); });
        step(^{ show("with Option the others", all); menus("the menus"); });
        step(^{ [a makeKeyAndOrderFront:nil]; [c makeKeyAndOrderFront:nil]; [NSApp sendAction:@selector(mergeAllWindows:) to:nil from:nil]; });
        step(^{ show("tabs again", all); });
        step(^{ press('W', 13, NSEventModifierFlagCommand | NSEventModifierFlagShift); });
        step(^{ show("with Shift all of them", all); });
        run_steps();

        printf("-- by themselves\n");
        NSWindow *e = window(@"Elm", 60, 300);
        NSWindow *(^another)(NSString *, NSWindowTabbingMode) = ^NSWindow *(NSString *t, NSWindowTabbingMode mode) {
            NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(300, 100, 200, 100) styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
            w.releasedWhenClosed = NO;
            w.title = t;
            w.tabbingIdentifier = @"trees";
            w.tabbingMode = mode;
            [w makeKeyAndOrderFront:nil];
            return w;
        };
        NSWindow *f = another(@"Fir", NSWindowTabbingModeAutomatic), *g = another(@"Ginkgo", NSWindowTabbingModePreferred), *h = another(@"Hazel", NSWindowTabbingModeDisallowed);
        step(^{ show("one that prefers it, beside the main window", @[ e, f, g, h ]); });
        step(^{
            NSWindow.allowsAutomaticWindowTabbing = NO;
            NSWindow *i = another(@"Ivy", NSWindowTabbingModePreferred);
            show("not when the app has turned it off", @[ i ]);
            [i close];
        });
        run_steps();

        printf("-- the Window menu's own calls\n");
        void (^list)(const char *) = ^(const char *what) {
            printf("%s:", what);
            for (NSMenuItem *i in window_menu.itemArray)
                if (i.action == @selector(makeKeyAndOrderFront:))
                    printf(" %s,", i.title.UTF8String);
            printf("\n");
        };
        list("the list");
        [NSApp addWindowsItem:e title:@"/tmp/Elder.txt" filename:YES];
        list("a file's name");
        [NSApp changeWindowsItem:e title:@"Zelkova" filename:NO];
        list("changed");
        [NSApp removeWindowsItem:e];
        list("removed");
        [NSApp updateWindowsItem:e];
        list("updated");
        f.excludedFromWindowsMenu = YES;
        step(^{ list("one that is excluded"); });
        run_steps();
        kill(server, SIGTERM);
        waitpid(server, NULL, 0);
    }
    return 0;
}
