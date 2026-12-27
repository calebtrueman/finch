/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-rail-test: the Rail (userland/shell/Rail, docs/design/FIELDWORK.md) on a
 * headless window server, by the pointer: names on hover, a click that brings an
 * app forward or opens it, a click that leaves the active app active, dragging to
 * pin, move, unpin and give up, and retracting for a full-screen window. The apps
 * are copies of this program in bundles made in a temporary folder, which is also
 * the Rail's home, so no preferences of the user's are read or written. Finch-only:
 * compare with the .expected file.
 *
 *   finch-rail-test SERVER RAIL-EXECUTABLE [folder for the pictures]
 */
#import <AppKit/AppKit.h>
#import <ImageIO/ImageIO.h>
#include <mach-o/dyld.h>
#include <signal.h>
#include <spawn.h>
#include <sys/wait.h>
#include "../WindowServer/FinchWSProtocol.h"

extern char **environ;
bool FWSConnect(void);
void FWSPostEvent(const FWSEvent *e);
CGImageRef FWSCopyScreenImage(void);
void FWSSetCursorVisible(bool v);
FWSWindowInfo *FWSCopyWindowList(uint32_t *count);
bool FWSGetInputState(FWSInputState *st);

#pragma mark - The apps

/* One has two windows; Two and Three have one. SIGUSR1: full screen, and back. */
static int
app(NSString *name)
{
    [NSApplication sharedApplication];
    [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
    int n = [name isEqualToString:@"One"] ? 2 : 1;
    NSMutableArray *windows = [NSMutableArray array];
    for (int i = 0; i < n; i++) {
        NSRect r = [name isEqualToString:@"One"] ? NSMakeRect(300 + 30 * i, 280 - 30 * i, 260, 160) : NSMakeRect(420, 90, 280, 200);
        NSWindow *w = [[NSWindow alloc] initWithContentRect:r
                                                  styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable
                                                    backing:NSBackingStoreBuffered defer:NO];
        w.releasedWhenClosed = NO;
        w.title = n > 1 ? [NSString stringWithFormat:@"%@ %d", name, i + 1] : name;
        [w makeKeyAndOrderFront:nil];
        [windows addObject:w];
    }
    signal(SIGUSR1, SIG_IGN);
    dispatch_source_t s = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGUSR1, 0, dispatch_get_main_queue());
    dispatch_source_set_event_handler(s, ^{ [windows[0] toggleFullScreen:nil]; });
    dispatch_resume(s);
    [NSApp run];
    return 0;
}

#pragma mark - The test

static NSString *home, *folder;
static pid_t rail;

/* A pointer event, y down from the screen's top. */
static void
post(uint32_t type, double x, double y)
{
    FWSEvent e = {.type = type, .screen_x = x, .screen_y = y};
    FWSPostEvent(&e);
    usleep(30000);
}

static void
click(double x, double y)
{
    post(FWS_EVENT_MOUSE_MOVED, x, y);
    post(FWS_EVENT_LEFT_DOWN, x, y);
    post(FWS_EVENT_LEFT_UP, x, y);
}

/* Where the Rail's item i is: the bar's 24, the mark's 50, 44 for each, 9 for the rule. */
static double
item(int i, int pinned)
{
    return 24 + 50 + 44 * i + 22 + (i >= pinned ? 9 : 0);
}

static void
drag(double x0, double y0, double x1, double y1, dispatch_block_t before_up)
{
    post(FWS_EVENT_MOUSE_MOVED, x0, y0);
    post(FWS_EVENT_LEFT_DOWN, x0, y0);
    for (int k = 1; k <= 6; k++)
        post(FWS_EVENT_LEFT_DRAGGED, x0 + (x1 - x0) * k / 6, y0 + (y1 - y0) * k / 6);
    usleep(150000);
    if (before_up)
        before_up();
    post(FWS_EVENT_LEFT_UP, x1, y1);
}

static BOOL
until(BOOL (^done)(void))
{
    for (int i = 0; i < 300; i++) {
        if (done())
            return YES;
        usleep(20000);
    }
    return NO;
}

/* The window of a process (0: any) that a block picks, while it's on the screen. */
static BOOL
find(BOOL (^is)(const FWSWindowInfo *w), FWSWindowInfo *out)
{
    uint32_t n;
    BOOL found = NO;
    FWSWindowInfo *list = FWSCopyWindowList(&n);
    for (uint32_t i = 0; i < n && !found; i++)
        if (list[i].on_screen && is(&list[i])) {
            if (out)
                *out = list[i];
            found = YES;
        }
    free(list);
    return found;
}

static BOOL
label(FWSWindowInfo *out)
{
    return find(^BOOL(const FWSWindowInfo *w) { return w->pid == rail && !strcmp(w->title, "Rail label"); }, out);
}

static BOOL
rail_window(FWSWindowInfo *out)
{
    return find(^BOOL(const FWSWindowInfo *w) { return w->pid == rail && w->frame.width == 48; }, out);
}

static void
show_label(const char *when)
{
    FWSWindowInfo w;
    usleep(250000);
    if (label(&w))
        printf("%s: a name beside the Rail at %g, centred on %g\n", when, w.frame.x, w.frame.y + w.frame.height / 2);
    else
        printf("%s: no name\n", when);
}

/* Which app is active, by its owner's name in the window list. */
static NSString *
active(void)
{
    FWSInputState st;
    if (!FWSGetInputState(&st) || !st.active_pid)
        return @"none";
    NSRunningApplication *a = [NSRunningApplication runningApplicationWithProcessIdentifier:st.active_pid];
    return a.localizedName ?: @"?";
}

static void
wait_active(NSString *name, const char *when)
{
    until(^BOOL { return [active() isEqualToString:name]; });
    printf("%s: %s is active\n", when, active().UTF8String);
}

static NSString *
pins(void)
{
    NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:[home stringByAppendingPathComponent:@"Library/Preferences/org.finch.Rail.plist"]];
    NSMutableArray *names = [NSMutableArray array];
    for (NSString *p in d[@"Pinned"])
        [names addObject:p.lastPathComponent.stringByDeletingPathExtension];
    return names.count ? [names componentsJoinedByString:@" "] : @"none";
}

static void
wait_pins(NSString *want, const char *when)
{
    until(^BOOL { return [pins() isEqualToString:want]; });
    usleep(200000); /* (and drawn) */
    printf("%s: pinned %s\n", when, pins().UTF8String);
}

static void
picture(NSString *name)
{
    if (!folder)
        return;
    CGImageRef im = FWSCopyScreenImage();
    CGImageDestinationRef d = CGImageDestinationCreateWithURL(
        (__bridge CFURLRef)[NSURL fileURLWithPath:[folder stringByAppendingPathComponent:name]], CFSTR("public.png"), 1, NULL);
    CGImageDestinationAddImage(d, im, NULL);
    CGImageDestinationFinalize(d);
    CFRelease(d);
    CGImageRelease(im);
}

static NSString *
make_app(NSString *name)
{
    char exe[4096];
    uint32_t size = sizeof exe;
    _NSGetExecutablePath(exe, &size);
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *path = [NSString stringWithFormat:@"%@/Apps/%@.app", home, name], *contents = [path stringByAppendingPathComponent:@"Contents"];
    [fm createDirectoryAtPath:[contents stringByAppendingPathComponent:@"MacOS"] withIntermediateDirectories:YES attributes:nil error:NULL];
    [fm copyItemAtPath:@(exe) toPath:[contents stringByAppendingFormat:@"/MacOS/%@", name] error:NULL];
    [@{@"CFBundleExecutable" : name, @"CFBundleName" : name, @"CFBundlePackageType" : @"APPL",
       @"CFBundleIdentifier" : [@"org.finch.railtest." stringByAppendingString:name]}
        writeToFile:[contents stringByAppendingPathComponent:@"Info.plist"] atomically:YES];
    return path;
}

static pid_t
start(NSString *exe)
{
    pid_t p = 0;
    /* (FINCH_TEST_NIGHT: for pictures in Night) */
    char *args[] = {(char *)exe.fileSystemRepresentation, getenv("FINCH_TEST_NIGHT") ? "-AppleInterfaceStyle" : NULL, "Dark", NULL};
    if (posix_spawn(&p, args[0], NULL, NULL, args, environ))
        printf("can't start %s\n", exe.lastPathComponent.UTF8String);
    return p;
}

static BOOL
shown(NSString *title)
{
    return until(^BOOL { return find(^BOOL(const FWSWindowInfo *w) { return !strcmp(w->title, title.UTF8String); }, NULL); });
}

int
main(int argc, char **argv)
{
    @autoreleasepool {
        NSString *bid = NSBundle.mainBundle.bundleIdentifier;
        if ([bid hasPrefix:@"org.finch.railtest."])
            return app(bid.pathExtension);
    }
    if (argc < 3)
        return 2;
    setvbuf(stdout, NULL, _IOLBF, 0);
    @autoreleasepool {
        char dir[] = "/tmp/finch-rail-test.XXXXXX";
        char real[4096];
        home = @(realpath(mkdtemp(dir), real));
        folder = argc > 3 ? @(argv[3]) : nil;
        setenv("HOME", home.fileSystemRepresentation, 1);
        setenv("CFFIXED_USER_HOME", home.fileSystemRepresentation, 1);
        setenv("FINCH_THEME", "Fieldwork", 1);
        NSString *sock = [home stringByAppendingPathComponent:@"ws"];
        setenv(FWS_SOCKET_ENV, sock.fileSystemRepresentation, 1);
        pid_t server;
        char *sargs[] = {argv[1], "--headless", "--size", "800x600", "--scale", "2", NULL};
        if (posix_spawn(&server, argv[1], NULL, NULL, sargs, environ))
            return 1;
        for (int i = 0; i < 200 && !FWSConnect(); i++)
            usleep(20000);
        FWSSetCursorVisible(false);
        NSString *one = make_app(@"One"), *two = make_app(@"Two"), *three = make_app(@"Three");
        NSString *prefs = [home stringByAppendingPathComponent:@"Library/Preferences"];
        [NSFileManager.defaultManager createDirectoryAtPath:prefs withIntermediateDirectories:YES attributes:nil error:NULL];
        [@{@"Pinned" : @[ one, three, [home stringByAppendingPathComponent:@"Apps/Gone.app"] ]}
            writeToFile:[prefs stringByAppendingPathComponent:@"org.finch.Rail.plist"] atomically:YES];

        rail = start(@(argv[2]));
        until(^BOOL { return rail_window(NULL); });
        pid_t p1 = start([one stringByAppendingPathComponent:@"Contents/MacOS/One"]);
        shown(@"One 2");
        pid_t p2 = start([two stringByAppendingPathComponent:@"Contents/MacOS/Two"]);
        shown(@"Two");
        wait_active(@"Two", "started");
        usleep(400000);

        printf("-- names\n");
        post(FWS_EVENT_MOUSE_MOVED, 24, item(0, 2));
        show_label("on One");
        picture(@"2026-12-27-fieldwork-rail-hover.png");
        post(FWS_EVENT_MOUSE_MOVED, 24, item(1, 2));
        show_label("on Three");
        post(FWS_EVENT_MOUSE_MOVED, 24, item(2, 2));
        show_label("on Two");
        post(FWS_EVENT_MOUSE_MOVED, 24, 44);
        show_label("on the mark");
        post(FWS_EVENT_MOUSE_MOVED, 24, 400);
        show_label("on nothing");
        post(FWS_EVENT_MOUSE_MOVED, 24, item(0, 2));
        post(FWS_EVENT_MOUSE_MOVED, 500, 400);
        show_label("off the Rail");

        printf("-- clicks\n");
        click(24, 400);
        usleep(200000);
        printf("a click on the Rail itself: %s is active\n", active().UTF8String);
        click(24, item(0, 2));
        wait_active(@"One", "One's");
        click(24, item(2, 2));
        wait_active(@"Two", "Two's");

        printf("-- menus\n");
        BOOL (^menu)(void) = ^BOOL {
          return find(^BOOL(const FWSWindowInfo *w) { return w->pid == rail && w->level == NSPopUpMenuWindowLevel; }, NULL);
        };
        post(FWS_EVENT_MOUSE_MOVED, 24, item(0, 2));
        post(FWS_EVENT_RIGHT_DOWN, 24, item(0, 2));
        post(FWS_EVENT_RIGHT_UP, 24, item(0, 2));
        BOOL up = until(menu);
        usleep(600000); /* (a second click so soon would choose) */
        printf("One's menu: %d, %s is active\n", up, active().UTF8String);
        click(600, 450);
        printf("a click in Two: menu gone %d, %s is active\n", until(^BOOL { return !menu(); }), active().UTF8String);
        click(24, 44);
        up = until(menu);
        usleep(600000);
        printf("the launcher: %d, %s is active\n", up, active().UTF8String);
        click(600, 450);
        printf("a click in Two: menu gone %d\n", until(^BOOL { return !menu(); }));

        printf("-- dragging\n");
        drag(24, item(2, 2), 30, 24 + 50 + 44 + 4, ^{ picture(@"2026-12-27-fieldwork-rail-pin.png"); });
        wait_pins(@"One Two Three Gone", "Two between them");
        drag(24, item(0, 3), 24, item(2, 3) + 10, nil);
        wait_pins(@"Two Three One Gone", "One to the end");
        drag(24, item(0, 3), 300, 300, ^{
          FWSEvent e = {.type = FWS_EVENT_KEY_DOWN, .key_code = 53, .length = 1, .characters = {0x1b}, .unmodified = {0x1b}};
          FWSPostEvent(&e);
          usleep(100000);
        });
        wait_pins(@"Two Three One Gone", "Escape");
        drag(24, item(1, 3), 300, 300, ^{ picture(@"2026-12-27-fieldwork-rail-unpin.png"); });
        wait_pins(@"Two One Gone", "Three dragged away");
        drag(24, item(0, 2), 300, 300, nil);
        wait_pins(@"One Gone", "Two dragged away");
        show_label("afterwards");

        printf("-- full screen\n");
        FWSWindowInfo w = {0};
        kill(p2, SIGUSR1);
        until(^BOOL { FWSWindowInfo r; return rail_window(&r) && r.alpha == 0; });
        rail_window(&w);
        printf("retracted: x %g alpha %g\n", w.frame.x + 0.0, w.alpha);
        picture(@"2026-12-27-fieldwork-rail-fullscreen.png");
        post(FWS_EVENT_MOUSE_MOVED, 0, 300);
        until(^BOOL { FWSWindowInfo r; return rail_window(&r) && r.frame.x == 0; });
        rail_window(&w);
        printf("at the edge: x %g alpha %g\n", w.frame.x + 0.0, w.alpha);
        post(FWS_EVENT_MOUSE_MOVED, 400, 300);
        until(^BOOL { FWSWindowInfo r; return rail_window(&r) && r.alpha == 0; });
        rail_window(&w);
        printf("left: x %g alpha %g\n", w.frame.x + 0.0, w.alpha);
        kill(p2, SIGUSR1);
        until(^BOOL { FWSWindowInfo r; return rail_window(&r) && r.frame.x == 0; });
        rail_window(&w);
        printf("windowed: x %g alpha %g\n", w.frame.x + 0.0, w.alpha);

        printf("-- an app that quits, and one the Rail opens\n");
        kill(p2, SIGTERM);
        waitpid(p2, NULL, 0);
        usleep(400000);
        post(FWS_EVENT_MOUSE_MOVED, 24, item(1, 1));
        show_label("where Two was");
        kill(p1, SIGTERM);
        waitpid(p1, NULL, 0);
        usleep(400000);
        click(24, item(0, 1));
        printf("One opened: %d\n", shown(@"One 2"));
        wait_active(@"One", "One's");
        __block pid_t opened = 0;
        find(^BOOL(const FWSWindowInfo *x) { opened = !strcmp(x->title, "One 2") ? x->pid : 0; return opened != 0; }, NULL);
        if (opened > 0)
            kill(opened, SIGTERM);
        if (rail > 0)
            kill(rail, SIGTERM);
        waitpid(rail, NULL, 0);
        kill(server, SIGTERM);
        waitpid(server, NULL, 0);
        [NSFileManager.defaultManager removeItemAtPath:home error:NULL];
    }
    return 0;
}
