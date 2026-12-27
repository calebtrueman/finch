/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-instrumentbar-test: the Instrument Bar's process (userland/shell/InstrumentBar,
 * docs/design/FIELDWORK.md) on a headless window server: the active app's menus keep to
 * the middle of the bar while it has the ends, and take all of it when it goes; there is
 * one bar, and none without a window server; its network and battery are there when
 * SystemConfiguration and IOKit have them; the launcher takes the keyboard without
 * taking the active app's place, finds an app and opens it; and the Rail's mark opens it
 * too. Then the user's accessibility settings, as NSWorkspace has them, and a Rail that
 * doesn't slide with Reduce Motion on. The apps and the home are temporary ones, as in
 * rail-test. Finch-only: compare with the .expected file.
 *
 *   finch-instrumentbar-test SERVER BAR-EXECUTABLE RAIL-EXECUTABLE [folder for the pictures]
 */
#include "desktop-test.h"
#import <IOKit/ps/IOPSKeys.h>
#import <IOKit/ps/IOPowerSources.h>
#import <SystemConfiguration/SystemConfiguration.h>

@interface Typed : NSView
@end
@implementation Typed
- (BOOL)acceptsFirstResponder { return YES; }
- (void)keyDown:(NSEvent *)e
{
    /* (what the app was typed, for the test to read) */
    NSString *p = [NSHomeDirectory() stringByAppendingPathComponent:@"typed"];
    NSString *had = [NSString stringWithContentsOfFile:p encoding:NSUTF8StringEncoding error:NULL] ?: @"";
    [[had stringByAppendingString:e.characters] writeToFile:p atomically:YES encoding:NSUTF8StringEncoding error:NULL];
}
@end

static int
app(NSString *name)
{
    [NSApplication sharedApplication];
    [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
    NSMenu *bar = [NSMenu new];
    for (NSString *title in @[ name, @"File", @"Edit" ]) {
        NSMenuItem *i = [bar addItemWithTitle:title action:nil keyEquivalent:@""];
        i.submenu = [[NSMenu alloc] initWithTitle:title];
        [i.submenu addItemWithTitle:@"Nothing" action:nil keyEquivalent:@""];
    }
    NSApp.mainMenu = bar;
    NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect([name isEqualToString:@"One"] ? 460 : 500, 90, 280, 200)
                                              styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskResizable
                                                backing:NSBackingStoreBuffered defer:NO];
    w.title = name;
    Typed *v = [Typed new];
    w.contentView = v;
    [w makeKeyAndOrderFront:nil];
    [w makeFirstResponder:v];
    signal(SIGUSR1, SIG_IGN);
    dispatch_source_t s = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGUSR1, 0, dispatch_get_main_queue());
    dispatch_source_set_event_handler(s, ^{ [w toggleFullScreen:nil]; });
    dispatch_resume(s);
    [NSApp run];
    return 0;
}

static int
options(void)
{
    NSWorkspace *w = NSWorkspace.sharedWorkspace;
    printf("reduce motion %d, increase contrast %d, reduce transparency %d, without colour %d, invert %d\n",
           w.accessibilityDisplayShouldReduceMotion, w.accessibilityDisplayShouldIncreaseContrast,
           w.accessibilityDisplayShouldReduceTransparency, w.accessibilityDisplayShouldDifferentiateWithoutColor,
           w.accessibilityDisplayShouldInvertColors);
    return 0;
}

static BOOL
window_at_level(NSInteger level, pid_t pid, FWSWindowInfo *out)
{
    return find(^BOOL(const FWSWindowInfo *w) { return w->level == level && (!pid || w->pid == pid); }, out);
}

static BOOL
launcher(void)
{
    return find(^BOOL(const FWSWindowInfo *w) { return !strcmp(w->title, "Launcher"); }, NULL);
}

static void
key(const char *text, uint32_t code)
{
    for (const char *c = text; *c; c++) {
        FWSEvent e = {.type = FWS_EVENT_KEY_DOWN, .key_code = code, .length = 1, .characters = {(uint16_t)*c}, .unmodified = {(uint16_t)*c}};
        FWSPostEvent(&e);
        e.type = FWS_EVENT_KEY_UP;
        FWSPostEvent(&e);
        usleep(30000);
    }
}

/* What the app has been typed, once it's `want`. */
static void
show_typed(NSString *want)
{
    NSString *p = [home stringByAppendingPathComponent:@"typed"];
    NSString * (^typed)(void) = ^{ return [NSString stringWithContentsOfFile:p encoding:NSUTF8StringEncoding error:NULL] ?: @""; };
    until(^BOOL { return [typed() isEqualToString:want]; });
    printf("the app was typed \"%s\"\n", typed().UTF8String);
}

static int
status_of(pid_t p)
{
    int st = 0;
    __block int *out = &st;
    BOOL ended = until(^BOOL { return waitpid(p, out, WNOHANG) == p; });
    if (!ended) {
        kill(p, SIGKILL);
        waitpid(p, NULL, 0);
        return -1;
    }
    return WIFEXITED(st) ? WEXITSTATUS(st) : -2;
}

/* The menu bar's window of an app, once it's as wide as it should be. */
static void
show_menus(pid_t pid, BOOL whole, const char *when)
{
    FWSInstruments (^ends)(void) = ^{
      FWSInputState st;
      return FWSGetInputState(&st) ? st.instruments : (FWSInstruments){-1, -1};
    };
    __block FWSWindowInfo w = {0};
    BOOL ok = until(^BOOL {
      FWSInstruments i = ends();
      return (i.left > 0 && i.right > 0) == !whole && window_at_level(NSMainMenuWindowLevel, pid, &w) && w.frame.x == i.left &&
             w.frame.x + w.frame.width == 800 - i.right;
    });
    printf("%s: its menus have %s: %d\n", when, whole ? "the whole bar" : "what's between the ends", ok);
}

int
main(int argc, char **argv)
{
    @autoreleasepool {
        NSString *bid = NSBundle.mainBundle.bundleIdentifier;
        if ([bid hasPrefix:@"org.finch.desktoptest."])
            return app(bid.pathExtension);
        if (argc == 2 && !strcmp(argv[1], "options"))
            return options();
    }
    if (argc < 4)
        return 2;
    setvbuf(stdout, NULL, _IOLBF, 0);
    @autoreleasepool {
        folder = argc > 4 ? @(argv[4]) : nil;
        NSString *bar_path = @(argv[2]), *rail_path = @(argv[3]);

        printf("-- without a window server\n");
        setenv(FWS_SOCKET_ENV, "/tmp/finch-no-such-server", 1);
        printf("the bar ends with %d, the Rail with %d\n", status_of(start(bar_path)), status_of(start(rail_path)));

        pid_t server = start_desktop(argv[1]);
        NSString *one = make_app(@"One"), *two = make_app(@"Two");
        make_app(@"Three");
        NSString *prefs = [home stringByAppendingPathComponent:@"Library/Preferences"];
        [@{@"Applications" : @[ [home stringByAppendingPathComponent:@"Apps"] ]}
            writeToFile:[prefs stringByAppendingPathComponent:@"org.finch.InstrumentBar.plist"] atomically:YES];
        [@{@"Pinned" : @[ one, two ]} writeToFile:[prefs stringByAppendingPathComponent:@"org.finch.Rail.plist"] atomically:YES];

        printf("-- the bar\n");
        pid_t p1 = start([one stringByAppendingPathComponent:@"Contents/MacOS/One"]);
        shown(@"One");
        show_menus(p1, YES, "no bar yet");
        pid_t bar = start(bar_path);
        show_menus(p1, NO, "the bar came");
        __block FWSWindowInfo w = {0};
        BOOL there = until(^BOOL { return find(^BOOL(const FWSWindowInfo *x) { return !strcmp(x->title, "Instrument Bar"); }, &w); });
        printf("it is at %g,%g %gx%g, under the menus: %d\n", w.frame.x, w.frame.y, w.frame.width, w.frame.height,
               there && w.level < NSMainMenuWindowLevel);
        printf("a second bar ends with %d\n", status_of(start(bar_path)));
        kill(bar, SIGKILL);
        waitpid(bar, NULL, 0);
        show_menus(p1, YES, "the bar was killed");
        bar = start(bar_path);
        show_menus(p1, NO, "it came back");
        pid_t rail = start(rail_path);
        until(^BOOL { return window_at_level(kCGDockWindowLevel, rail, NULL); });
        usleep(500000);
        printf("%s is active\n", active().UTF8String);
        picture(@"2026-12-27-fieldwork-bar.png");

        printf("-- what it says\n");
        /* its right end holds the clock, and what the system has of a network and a battery */
        id info = CFBridgingRelease(IOPSCopyPowerSourcesInfo());
        BOOL battery = NO;
        for (id s in CFBridgingRelease(IOPSCopyPowerSourcesList((__bridge CFTypeRef)info)))
            battery |= [((__bridge NSDictionary *)IOPSGetPowerSourceDescription((__bridge CFTypeRef)info, (__bridge CFTypeRef)s))[@kIOPSTypeKey]
                isEqual:@kIOPSInternalBatteryType];
        SCDynamicStoreRef store = SCDynamicStoreCreate(NULL, CFSTR("test"), NULL, NULL);
        FWSInputState st;
        FWSGetInputState(&st);
        CGFloat em = [@"0" sizeWithAttributes:@{NSFontAttributeName : [NSFont monospacedSystemFontOfSize:11 weight:NSFontWeightMedium]}].width;
        /* (the clock is 13 to 19 characters; the others 7 to 11 and 2 to 4, with their marks and gaps) */
        CGFloat least = 14 + 13 * em + (battery ? 28 + 2 * em + 20 : 0) + (store ? 12 + 3 * em + 20 : 0);
        CGFloat most = 14 + 21 * em + 24 + (battery ? 28 + 4 * em + 22 : 0) + (store ? 12 + 11 * em + 22 : 0);
        printf("it has room for just what the system has: %d\n", st.instruments.right >= least && st.instruments.right <= most);
        BOOL (^menu)(void) = ^BOOL {
          return find(^BOOL(const FWSWindowInfo *x) { return x->pid == bar && x->level == NSPopUpMenuWindowLevel; }, NULL);
        };
        click(800 - 20, 12);
        BOOL up = until(menu);
        usleep(600000); /* (a second click so soon would choose) */
        picture(@"2026-12-27-fieldwork-bar-menu.png");
        printf("the last one's menu: %d, %s is active\n", up, active().UTF8String);
        click(600, 450);
        printf("a click elsewhere: gone %d\n", until(^BOOL { return !menu(); }));

        printf("-- the launcher\n");
        key("a", 0);
        show_typed(@"a");
        click(30, 12);
        printf("shown %d, ", until(^BOOL { return launcher(); }));
        printf("%s is active\n", active().UTF8String);
        usleep(400000);
        picture(@"2026-12-27-fieldwork-launcher.png");
        key("t", 17);
        usleep(200000);
        key("\x1b", 53);
        printf("Escape: gone %d\n", until(^BOOL { return !launcher(); }));
        key("b", 11);
        show_typed(@"ab");
        click(30, 12);
        until(^BOOL { return launcher(); });
        click(600, 450);
        printf("a click elsewhere: gone %d\n", until(^BOOL { return !launcher(); }));
        key("c", 8);
        show_typed(@"abc");
        click(24, 44);
        printf("from the Rail's mark: %d\n", until(^BOOL { return launcher(); }));
        usleep(300000);
        key("tw", 17);
        usleep(300000);
        picture(@"2026-12-27-fieldwork-launcher-typed.png");
        key("\r", 36);
        printf("\"tw\" and Return: gone %d\n", until(^BOOL { return !launcher(); }));
        printf("Two opened: %d\n", shown(@"Two"));
        wait_active(@"Two", "Two's");
        __block pid_t p2 = 0;
        find(^BOOL(const FWSWindowInfo *x) { p2 = !strcmp(x->title, "Two") ? x->pid : 0; return p2 != 0; }, NULL);

        printf("-- Reduce Motion\n");
        /* where the Rail is seen on its way out: some places with motion, none without */
        for (int reduced = 0; reduced < 2; reduced++) {
            if (reduced) {
                kill(rail, SIGKILL);
                waitpid(rail, NULL, 0);
                [@{@"reduceMotion" : @YES} writeToFile:[prefs stringByAppendingPathComponent:@"com.apple.universalaccess.plist"] atomically:YES];
                rail = start(rail_path);
                until(^BOOL { return window_at_level(kCGDockWindowLevel, rail, NULL); });
                usleep(500000);
            }
            char *args[] = {argv[0], "options", NULL};
            pid_t child;
            posix_spawn(&child, argv[0], NULL, NULL, args, environ);
            waitpid(child, NULL, 0);
            kill(p2, SIGUSR1);
            int between = 0;
            for (int i = 0; i < 20000; i++) {
                FWSWindowInfo r;
                if (!window_at_level(kCGDockWindowLevel, rail, &r) || (r.frame.x < 0 && r.alpha == 0))
                    break;
                between += r.frame.x < 0 && r.frame.x > 1 - r.frame.width; /* (out, it keeps a point on the screen) */
            }
            printf("the Rail slid: %d\n", between > 0);
            kill(p2, SIGUSR1);
            until(^BOOL { FWSWindowInfo r; return window_at_level(kCGDockWindowLevel, rail, &r) && r.frame.x == 0; });
        }

        printf("-- the window server ends\n");
        kill(p1, SIGTERM);
        if (p2 > 0)
            kill(p2, SIGTERM);
        waitpid(p1, NULL, 0);
        kill(server, SIGTERM);
        waitpid(server, NULL, 0);
        printf("the bar ends with %d, the Rail with %d\n", status_of(bar), status_of(rail));
        [NSFileManager.defaultManager removeItemAtPath:home error:NULL];
    }
    return 0;
}
