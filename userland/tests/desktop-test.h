/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * For the tests of the desktop's own processes (rail-test, instrumentbar-test): a headless
 * window server and a temporary home, input by the pointer and keys, the window list, and apps
 * that are copies of the test's own program.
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

static NSString *home, *folder;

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

/* Waits for something to be so: long, as an emulated system on a busy host is slow. */
static BOOL
until(BOOL (^done)(void))
{
    for (NSDate *end = [NSDate dateWithTimeIntervalSinceNow:getenv("FINCH_TEST_WAIT") ? atof(getenv("FINCH_TEST_WAIT")) : 90]; end.timeIntervalSinceNow > 0; usleep(20000))
        if (done())
            return YES;
    return done();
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
       @"CFBundleIdentifier" : [@"org.finch.desktoptest." stringByAppendingString:name]}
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

/* A window server, with a temporary folder as the home of all that's started. */
static pid_t
start_desktop(const char *server_path)
{
    char dir[] = "/tmp/finch-desktop-test.XXXXXX";
    char real[4096];
    home = @(realpath(mkdtemp(dir), real));
    setenv("HOME", home.fileSystemRepresentation, 1);
    setenv("CFFIXED_USER_HOME", home.fileSystemRepresentation, 1);
    setenv("FINCH_THEME", "Fieldwork", 1);
    setenv(FWS_SOCKET_ENV, [home stringByAppendingPathComponent:@"ws"].fileSystemRepresentation, 1);
    NSString *prefs = [home stringByAppendingPathComponent:@"Library/Preferences"];
    [NSFileManager.defaultManager createDirectoryAtPath:prefs withIntermediateDirectories:YES attributes:nil error:NULL];
    pid_t server = 0;
    char *args[] = {(char *)server_path, "--headless", "--size", "800x600", "--scale", "2", NULL};
    if (posix_spawn(&server, server_path, NULL, NULL, args, environ))
        exit(1);
    until(^BOOL { return FWSConnect(); });
    FWSSetCursorVisible(false);
    return server;
}
