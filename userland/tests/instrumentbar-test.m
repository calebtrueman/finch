/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-instrumentbar-test: the Instrument Bar's process (userland/shell/InstrumentBar,
 * docs/design/FIELDWORK.md) on a headless window server: the active app's menus keep to
 * the middle of the bar while it has the ends, and take all of it when it goes; there is
 * one bar, and none without a window server; its network and battery are there when
 * SystemConfiguration and IOKit have them; the launcher takes the keyboard without
 * taking the active app's place, finds an app and opens it; and the Rail's mark opens it
 * too. Then the user's accessibility settings, as NSWorkspace has them, and a Rail that
 * doesn't slide with Reduce Motion on. Then the test is the login window, and the launcher logs
 * out and restarts: the apps are asked to quit, one says no, one doesn't answer, and the login
 * window hears of it when none is left. The apps and the home are temporary ones, as in
 * rail-test. Finch-only: compare with the .expected file.
 *
 *   finch-instrumentbar-test SERVER BAR-EXECUTABLE RAIL-EXECUTABLE FINCH-APPLEEVENTSD [folder for the pictures]
 */
#include "desktop-test.h"
#import <IOKit/ps/IOPSKeys.h>
#import <IOKit/ps/IOPowerSources.h>
#import <SystemConfiguration/SystemConfiguration.h>
#include <mach/mach.h>
#include <servers/bootstrap.h>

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

bool FWSClaimRole(int32_t role);
void FWSSetKeyLayout(const char *identifier);
size_t FWSListClients(int32_t *pids, size_t room);
void FWSSetSession(uid_t uid, bool open);
void FWSUnlock(void);
void FWSSetEventHandler(void (*callback)(const FWSEvent *e, void *info), void *info);

/* An app that stays open while there's a file that says so. */
@interface Stays : NSObject <NSApplicationDelegate>
@end
@implementation Stays
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)a
{
    NSString *p = [NSHomeDirectory() stringByAppendingPathComponent:[@"stays-" stringByAppendingString:NSBundle.mainBundle.bundleIdentifier.pathExtension]];
    return [NSFileManager.defaultManager fileExistsAtPath:p] ? NSTerminateCancel : NSTerminateNow;
}
@end

static int
app(NSString *name)
{
    [NSApplication sharedApplication];
    [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
    static Stays *stays;
    NSApp.delegate = stays = [Stays new];
    if ([name isEqualToString:@"Quiet"]) { /* an app that never has a window */
        [NSApp run];
        return 0;
    }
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

/* The bar's application with the test's program in it, whose power messages are the test's (power-messages.c). */
static NSString *
powerless(NSString *path)
{
    char exe[4096], real[4096];
    uint32_t size = sizeof exe;
    _NSGetExecutablePath(exe, &size);
    NSString *program = [[@(realpath(exe, real)) stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"finch-instrumentbar-powerless"];
    NSString *app = [[[path stringByDeletingLastPathComponent] stringByDeletingLastPathComponent] stringByDeletingLastPathComponent];
    NSString *copy = [home stringByAppendingPathComponent:@"InstrumentBar.app"], *in = [copy stringByAppendingPathComponent:@"Contents/MacOS/InstrumentBar"];
    NSFileManager *fm = NSFileManager.defaultManager;
    NSError *e = nil;
    if (![fm copyItemAtPath:app toPath:copy error:&e] || ![fm removeItemAtPath:in error:&e] || ![fm copyItemAtPath:program toPath:in error:&e]) {
        printf("no bar for the test: %s\n", e.description.UTF8String);
        exit(1);
    }
    return in;
}

/* How long the bar waits for an app that is asked to quit, from its next start: a minute, or when the test
   has one that won't answer, less. */
static pid_t
start_bar(pid_t had, NSString *path, double patience)
{
    if (had) {
        kill(had, SIGKILL);
        waitpid(had, NULL, 0);
    }
    NSString *file = [home stringByAppendingPathComponent:@"Library/Preferences/org.finch.InstrumentBar.plist"];
    [@{@"Applications" : @[ [home stringByAppendingPathComponent:@"Apps"] ], @"QuitTimeout" : @(patience)} writeToFile:file atomically:YES];
    setenv("FINCH_TEST_POWER", [home stringByAppendingPathComponent:@"power"].fileSystemRepresentation, 1);
    pid_t bar = start(path);
    until(^BOOL { return window_at_level(NSMainMenuWindowLevel - 1, bar, NULL); });
    return bar;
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

static int requested;

static void
login_window_event(const FWSEvent *e, void *info)
{
    if (e->type == FWS_EVENT_SESSION_REQUEST)
        requested = (int)e->button;
}

static int
request_after(double seconds)
{
    for (NSDate *end = [NSDate dateWithTimeIntervalSinceNow:seconds]; !requested && end.timeIntervalSinceNow > 0;)
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.02, false);
    int r = requested;
    requested = 0;
    return r;
}

static BOOL
window_of_alert(pid_t bar, FWSWindowInfo *out)
{
    return find(^BOOL(const FWSWindowInfo *w) { return w->pid == bar && w->level != NSMainMenuWindowLevel - 1 && w->level < NSPopUpMenuWindowLevel; }, out);
}

/* The bar's question or answer, once it's the window with the keyboard. */
static BOOL
alert_shown(pid_t bar)
{
    BOOL ok = until(^BOOL {
      FWSInputState st;
      return FWSGetInputState(&st) && st.active_pid == bar &&
             window_of_alert(bar, NULL);
    });
    usleep(400000);
    return ok;
}

static BOOL
ended(pid_t p)
{
    return until(^BOOL { return waitpid(p, NULL, WNOHANG) == p; });
}

static BOOL
runs(pid_t p)
{
    return waitpid(p, NULL, WNOHANG) == 0;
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
    if (argc < 5)
        return 2;
    setvbuf(stdout, NULL, _IOLBF, 0);
    @autoreleasepool {
        folder = argc > 5 ? @(argv[5]) : nil;
        NSString *bar_path = @(argv[2]), *rail_path = @(argv[3]);

        printf("-- without a window server\n");
        setenv(FWS_SOCKET_ENV, "/tmp/finch-no-such-server", 1);
        printf("the bar ends with %d, the Rail with %d\n", status_of(start(bar_path)), status_of(start(rail_path)));

        pid_t server = start_desktop(argv[1]);
        char service[64];
        snprintf(service, sizeof service, "org.finch.test.appleeventsd.%d", getpid());
        setenv("FINCH_APPLEEVENTSD", service, 1);
        char *ae[] = {argv[4], "--service", service, NULL};
        pid_t events = 0;
        if (posix_spawn(&events, argv[4], NULL, NULL, ae, environ))
            return 1;
        /* (launchd has its name there before any app; an app that looks for it too early gets no events) */
        const char *name = service;
        until(^BOOL {
          mach_port_t port = MACH_PORT_NULL;
          BOOL there = bootstrap_look_up(bootstrap_port, name, &port) == KERN_SUCCESS;
          if (there)
              mach_port_deallocate(mach_task_self(), port);
          return there;
        });
        NSString *one = make_app(@"One"), *two = make_app(@"Two");
        make_app(@"Three");
        NSString *prefs = [home stringByAppendingPathComponent:@"Library/Preferences"];
        [@{@"Pinned" : @[ one, two ]} writeToFile:[prefs stringByAppendingPathComponent:@"org.finch.Rail.plist"] atomically:YES];

        printf("-- the bar\n");
        pid_t p1 = start([one stringByAppendingPathComponent:@"Contents/MacOS/One"]);
        shown(@"One");
        show_menus(p1, YES, "no bar yet");
        bar_path = powerless(bar_path);
        pid_t bar = start_bar(0, bar_path, 60);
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
            /* (until it's out, however long this system takes to get to it) */
            for (NSDate *end = [NSDate dateWithTimeIntervalSinceNow:30]; end.timeIntervalSinceNow > 0; usleep(1000)) {
                FWSWindowInfo r;
                if (!window_at_level(kCGDockWindowLevel, rail, &r) || (r.frame.x < 0 && r.alpha == 0))
                    break;
                between += r.frame.x < 0 && r.frame.x > 1 - r.frame.width; /* (out, it keeps a point on the screen) */
            }
            printf("the Rail slid: %d\n", between > 0);
            kill(p2, SIGUSR1);
            until(^BOOL { FWSWindowInfo r; return window_at_level(kCGDockWindowLevel, rail, &r) && r.frame.x == 0; });
        }

        printf("-- logging out\n");
        /* (Two was the bar's child, not this process's) */
        kill(p2, SIGTERM);
        until(^BOOL { return kill(p2, 0) != 0; });
        p2 = start([two stringByAppendingPathComponent:@"Contents/MacOS/Two"]);
        shown(@"Two");
        wait_active(@"Two", "both run");
        click(30, 12);
        until(^BOOL { return launcher(); });
        key("log", 37);
        key("\r", 36);
        usleep(300000);
        printf("no session: \"log\" and Return do nothing: %d\n", launcher() && runs(p1) && runs(p2));
        key("\x1b", 53);
        until(^BOOL { return !launcher(); });

        printf("the test is the login window: %d\n", FWSClaimRole(FWS_ROLE_LOGIN_WINDOW));
        FWSSetEventHandler(login_window_event, NULL);
        FWSSetSession(getuid(), true);
        click(30, 12);
        until(^BOOL { return launcher(); });
        key("log", 37);
        usleep(300000);
        picture(@"2026-12-27-fieldwork-logout-typed.png");
        key("\r", 36);
        printf("\"log\" and Return: it asks %d\n", alert_shown(bar));
        picture(@"2026-12-27-fieldwork-logout-ask.png");
        key("\x1b", 53);
        wait_active(@"Two", "Escape");
        printf("nothing asked for: %d, both run: %d\n", request_after(1), runs(p1) && runs(p2));

        void (^log_out)(void) = ^{
          click(30, 12);
          until(^BOOL { return launcher(); });
          key("log", 37);
          usleep(200000);
          key("\r", 36);
          alert_shown(bar);
          key("\r", 36);
        };
        NSString *refusal = [home stringByAppendingPathComponent:@"stays-One"];
        [@"" writeToFile:refusal atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        log_out();
        printf("Two, in front, quits: %d\n", ended(p2));
        printf("One stays open, and the bar says so: %d\n", alert_shown(bar));
        picture(@"2026-12-27-fieldwork-logout-stays.png");
        printf("asked of the login window: %d, One runs: %d\n", request_after(1), runs(p1));
        key("\r", 36);
        wait_active(@"One", "OK");
        [NSFileManager.defaultManager removeItemAtPath:refusal error:NULL];

        bar = start_bar(bar, bar_path, 3);
        kill(p1, SIGSTOP);
        log_out();
        /* (the question is the one alert, this the other) */
        until(^BOOL { return !window_of_alert(bar, NULL); });
        printf("One doesn't answer: %d\n", alert_shown(bar));
        picture(@"2026-12-27-fieldwork-logout-silent.png");
        printf("asked of the login window: %d\n", request_after(1));
        kill(p1, SIGCONT); /* (and now it does) */
        printf("it quits after all: %d\n", ended(p1));
        key("\r", 36);
        bar = start_bar(bar, bar_path, 60);

        p1 = start([one stringByAppendingPathComponent:@"Contents/MacOS/One"]);
        shown(@"One");
        until(^BOOL { return [active() isEqualToString:@"One"]; });
        click(30, 12);
        until(^BOOL { return launcher(); });
        key("\t", 48);
        usleep(200000);
        picture(@"2026-12-27-fieldwork-logout-focus.png");
        key(" ", 49);
        BOOL (^its_menu)(void) = ^BOOL {
          return find(^BOOL(const FWSWindowInfo *x) { return x->pid == bar && x->level == NSPopUpMenuWindowLevel && strcmp(x->title, "Launcher"); }, NULL);
        };
        BOOL opened = until(its_menu);
        usleep(300000);
        picture(@"2026-12-27-fieldwork-logout-menu.png");
        key("\x1b", 53);
        printf("Tab and Space: its menu %d, Escape: gone %d, the launcher is there %d\n", opened, until(^BOOL { return !its_menu(); }), launcher());
        /* all at once: what's typed before the menu is there is the menu's */
        FWSEvent typed[7] = {{.key_code = 49, .characters = {' '}, .unmodified = {' '}},
                             {.key_code = 125, .characters = {NSDownArrowFunctionKey}, .unmodified = {NSDownArrowFunctionKey}}};
        typed[2] = typed[3] = typed[4] = typed[5] = typed[1];
        typed[6] = (FWSEvent){.key_code = 36, .characters = {'\r'}, .unmodified = {'\r'}};
        for (int i = 0; i < 7; i++) {
            typed[i].length = 1;
            typed[i].type = FWS_EVENT_KEY_DOWN;
            FWSPostEvent(&typed[i]);
            typed[i].type = FWS_EVENT_KEY_UP;
            FWSPostEvent(&typed[i]);
        }
        printf("Space and the fifth: it asks %d\n", alert_shown(bar));
        key("\r", 36);
        printf("One quits: %d, asked of the login window: %d\n", ended(p1), request_after(120));

        printf("-- the keyboard's ways\n");
        /* (a real session is there before its bar) */
        bar = start_bar(bar, bar_path, 60);
        usleep(500000);
        p1 = start([one stringByAppendingPathComponent:@"Contents/MacOS/One"]);
        shown(@"One");
        wait_active(@"One", "One again");
        void (^q)(uint64_t) = ^(uint64_t modifiers) {
          FWSEvent e = {.type = FWS_EVENT_KEY_DOWN, .key_code = 12, .length = 1, .characters = {'q'}, .unmodified = {'q'}, .modifiers = modifiers};
          FWSPostEvent(&e);
          e.type = FWS_EVENT_KEY_UP;
          FWSPostEvent(&e);
        };
        __block FWSInputState now;
        q(NSEventModifierFlagCommand | NSEventModifierFlagControl);
        printf("Control-Command-Q: asked of the login window: %d, locked %d\n", request_after(120),
               FWSGetInputState(&now) && (now.flags & FWS_INPUT_LOCKED));
        usleep(300000);
        picture(@"2026-12-27-fieldwork-lock-covered.png");
        q(NSEventModifierFlagCommand | NSEventModifierFlagShift | NSEventModifierFlagOption);
        printf("locked, the keys do nothing: %d, One runs %d\n", request_after(2), runs(p1));
        FWSUnlock();
        wait_active(@"One", "unlocked");
        /* the computer goes to sleep, or so the bar is told */
        kill(bar, SIGUSR2);
        printf("the system will sleep: asked of the login window: %d, locked %d\n", request_after(120),
               FWSGetInputState(&now) && (now.flags & FWS_INPUT_LOCKED));
        __block NSString *said = nil;
        until(^BOOL {
          said = [NSString stringWithContentsOfFile:[home stringByAppendingPathComponent:@"power"] encoding:NSUTF8StringEncoding error:NULL];
          return [said hasSuffix:@"\n"];
        });
        printf("%s", said.UTF8String ?: "it never answered\n");
        picture(@"2026-12-28-fieldwork-lock-sleep.png");
        FWSUnlock();
        wait_active(@"One", "unlocked");
        /* another keyboard layout, from the session's menu: its keys are where that has them */
        click(30, 12);
        until(^BOOL { return launcher(); });
        key("\t", 48);
        key(" ", 49);
        until(its_menu);
        void (^arrow)(uint32_t, unichar) = ^(uint32_t code, unichar c) {
          FWSEvent e = {.type = FWS_EVENT_KEY_DOWN, .key_code = code, .length = 1, .characters = {c}, .unmodified = {c}};
          FWSPostEvent(&e);
          e.type = FWS_EVENT_KEY_UP;
          FWSPostEvent(&e);
          usleep(100000);
        };
        for (int i = 0; i < 3; i++)
            arrow(125, NSDownArrowFunctionKey);
        arrow(124, NSRightArrowFunctionKey);
        usleep(300000);
        picture(@"2026-12-28-fieldwork-session-keyboard.png");
        for (int i = 0; i < 2; i++)
            arrow(125, NSDownArrowFunctionKey);
        key("\r", 36);
        printf("the menu's third layout: %d\n", until(^BOOL { return FWSGetInputState(&now) && !strcmp(now.key_layout, "com.apple.keylayout.French"); }));
        key("\x1b", 53);
        until(^BOOL { return !launcher(); });
        wait_active(@"One", "Escape");
        sleep(1);
        q(NSEventModifierFlagCommand | NSEventModifierFlagControl);
        printf("Control-Command and the key a U.S. keyboard has Q at: %d\n", request_after(1));
        FWSEvent at_a = {.type = FWS_EVENT_KEY_DOWN, .key_code = 0, .length = FWS_KEY_BY_LAYOUT, .modifiers = NSEventModifierFlagCommand | NSEventModifierFlagControl};
        FWSPostEvent(&at_a);
        at_a.type = FWS_EVENT_KEY_UP;
        FWSPostEvent(&at_a);
        printf("and the one a French one has it at: %d\n", request_after(120));
        FWSUnlock();
        wait_active(@"One", "unlocked");
        FWSSetKeyLayout("com.apple.keylayout.US");
        sleep(1);
        /* nobody touches it (the bar reads the setting each time, and looks every five seconds) */
        void (^idle)(int) = ^(int seconds) {
          CFPreferencesSetAppValue(CFSTR("idleTime"), (__bridge CFNumberRef)@(seconds), CFSTR("com.apple.screensaver"));
          CFPreferencesAppSynchronize(CFSTR("com.apple.screensaver"));
        };
        idle(0);
        printf("left alone, set to never: asked of the login window: %d\n", request_after(9));
        idle(2);
        printf("set to two seconds: asked of the login window: %d, locked %d\n", request_after(120),
               FWSGetInputState(&now) && (now.flags & FWS_INPUT_LOCKED));
        idle(0);
        FWSUnlock();
        wait_active(@"One", "unlocked");
        q(NSEventModifierFlagCommand | NSEventModifierFlagShift);
        printf("Shift-Command-Q: it asks %d\n", alert_shown(bar));
        key("\x1b", 53);
        wait_active(@"One", "Escape");
        pid_t quiet = start([make_app(@"Quiet") stringByAppendingPathComponent:@"Contents/MacOS/Quiet"]);
        /* it's an app of the session once the window server knows it */
        until(^BOOL {
          int32_t clients[256];
          size_t n = FWSListClients(clients, 256);
          for (size_t i = 0; i < MIN(n, 256); i++)
              if (clients[i] == quiet)
                  return YES;
          return NO;
        });
        printf("Quiet has no window: %d, and runs: %d\n", !find(^BOOL(const FWSWindowInfo *x) { return x->pid == quiet; }, NULL), runs(quiet));
        q(NSEventModifierFlagCommand | NSEventModifierFlagShift | NSEventModifierFlagOption);
        printf("with Option: One quits %d, Quiet %d, asked of the login window: %d\n", ended(p1), ended(quiet), request_after(120));

        FWSSetSession(getuid(), false);
        printf("the session ends, the bar with %d, the Rail with %d\n", status_of(bar), status_of(rail));

        printf("-- the window server ends\n");
        bar = start(bar_path);
        rail = start(rail_path);
        until(^BOOL { return window_at_level(kCGDockWindowLevel, rail, NULL) && window_at_level(NSMainMenuWindowLevel - 1, bar, NULL); });
        kill(server, SIGTERM);
        waitpid(server, NULL, 0);
        printf("the bar ends with %d, the Rail with %d\n", status_of(bar), status_of(rail));
        kill(events, SIGTERM);
        waitpid(events, NULL, 0);
        [NSFileManager.defaultManager removeItemAtPath:home error:NULL];
    }
    return 0;
}
