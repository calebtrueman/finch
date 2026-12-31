/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What the tests of Files (filemanager-test, files-desktop-test) share: a temporary home with Files, two
 * apps that open files, and folders in it, on a headless window server; keys, drags and waiting for what comes of them.
 */
#import "desktop-test.h"
#include "fsevents-host.h"
#include <mach/mach.h>
#include <servers/bootstrap.h>
#include <sys/stat.h>
#include <sys/xattr.h>

static pid_t server, events;
static NSString *docs, *picture_of_drag;
static NSSet<NSNumber *> *before; /* (the apps that ran before the test) */
enum { HEADER = 28 };

/* An app of the test's: writes what it's asked to open into a file beside its bundle. */
@interface Opener : NSObject <NSApplicationDelegate>
@end
@implementation Opener
- (void)application:(NSApplication *)a openURLs:(NSArray<NSURL *> *)urls
{
    NSString *names = [[urls valueForKey:@"lastPathComponent"] componentsJoinedByString:@" "], *me = NSBundle.mainBundle.bundlePath.lastPathComponent;
    [([me isEqualToString:@"Reader.app"] ? names : [NSString stringWithFormat:@"%@ in %@", names, me])
        writeToFile:[NSHomeDirectory() stringByAppendingPathComponent:@"opened"] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
}
@end

static int
app(void)
{
    static Opener *o;
    o = [Opener new];
    [NSApplication sharedApplication].delegate = o;
    [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
    [NSApp run];
    return 0;
}

static void
press(uint32_t code, uint16_t c, NSUInteger flags)
{
    if ((flags & NSEventModifierFlagShift) && c < 128)
        c = (uint16_t)toupper(c);
    for (int i = 0; i < 2; i++) {
        FWSEvent e = {.type = i ? FWS_EVENT_KEY_UP : FWS_EVENT_KEY_DOWN, .key_code = code, .modifiers = (uint32_t)flags,
                      .length = 1, .characters = {c}, .unmodified = {c}};
        FWSPostEvent(&e);
        usleep(20000);
    }
    usleep(150000);
}

static void
type(const char *text)
{
    for (; *text; text++)
        press(*text == ' ' ? 49 : 0, (uint16_t)*text, 0);
}

enum { CMD = NSEventModifierFlagCommand, SHIFT = NSEventModifierFlagShift, OPT = NSEventModifierFlagOption };
#define RETURN press(36, '\r', 0)
#define ESCAPE press(53, 0x1b, 0)
#define DOWN press(125, NSDownArrowFunctionKey, 0)
#define UP press(126, NSUpArrowFunctionKey, 0)

static NSString *
at(NSString *path)
{
    return [docs stringByAppendingPathComponent:path];
}

static BOOL
there(NSString *path)
{
    struct stat st;
    return lstat(at(path).fileSystemRepresentation, &st) == 0;
}

static BOOL
comes(NSString *path)
{
    return until(^BOOL { return there(path); });
}

static BOOL
goes(NSString *path)
{
    return until(^BOOL { return !there(path); });
}

static void
write_file(NSString *path, NSString *text)
{
    [NSFileManager.defaultManager createDirectoryAtPath:at(path).stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:NULL];
    [text writeToFile:at(path) atomically:YES encoding:NSUTF8StringEncoding error:NULL];
}

static NSString *
text_of(NSString *path)
{
    return [NSString stringWithContentsOfFile:at(path) encoding:NSUTF8StringEncoding error:NULL] ?: @"(none)";
}

/* What the screen shows below the bar, whose clock goes on. */
static NSData *
screen(void)
{
    CGImageRef im = FWSCopyScreenImage();
    NSData *d = im ? CFBridgingRelease(CGDataProviderCopyData(CGImageGetDataProvider(im))) : nil;
    CGImageRelease(im);
    return [d subdataWithRange:NSMakeRange(d.length / 20, d.length - d.length / 20)];
}

/* Until the picture on the screen has stayed as it is for a while. */
static void
settle(void)
{
    NSData *last = nil;
    for (int i = 0, same = 0; i < 80 && same < 5; i++) {
        usleep(100000);
        NSData *now = screen();
        same = [now isEqual:last] ? same + 1 : 0;
        last = now;
    }
}

/* The key window's frame, of the window with a title. */
static FWSWindowInfo
window(NSString *title)
{
    FWSWindowInfo w = {0};
    find(^BOOL(const FWSWindowInfo *x) { return !strcmp(x->title, title.UTF8String); }, &w);
    return w;
}

static BOOL
closed(NSString *title)
{
    return until(^BOOL { return !find(^BOOL(const FWSWindowInfo *x) { return !strcmp(x->title, title.UTF8String); }, NULL); });
}

/* A window of the app's over another: a question or a message. */
static BOOL
asks(void)
{
    BOOL ok = until(^BOOL { return find(^BOOL(const FWSWindowInfo *x) { return x->title[0] == 0 && x->frame.width > 200 && x->frame.width < 500 && x->frame.height > 80 && x->level < NSMainMenuWindowLevel; }, NULL); });
    settle();
    return ok;
}

static NSPoint
row(FWSWindowInfo w, int i)
{
    return NSMakePoint(w.frame.x + 240, w.frame.y + 52 + 2 + HEADER + 24 * i + 12);
}

/* How many rows a window's list shows from its top on, by what is drawn where the names are. */
static int
rows(FWSWindowInfo w)
{
    CGImageRef im = FWSCopyScreenImage();
    if (!im)
        return -1;
    size_t width = CGImageGetWidth(im), height = CGImageGetHeight(im);
    double scale = width / [NSScreen mainScreen].frame.size.width;
    CGColorSpaceRef rgb = CGColorSpaceCreateDeviceRGB();
    CGContextRef c = CGBitmapContextCreate(NULL, width, height, 8, width * 4, rgb, (uint32_t)kCGImageAlphaNoneSkipLast);
    CGColorSpaceRelease(rgb);
    CGContextDrawImage(c, CGRectMake(0, 0, width, height), im);
    CGImageRelease(im);
    const uint8_t *all = CGBitmapContextGetData(c);
    const uint8_t *(^pixel)(double, double) = ^(double x, double y) { return all + ((size_t)(y * scale) * width + (size_t)(x * scale)) * 4; };
    const uint8_t *empty = pixel(w.frame.x + 250, w.frame.y + w.frame.height - 28 - 8);
    int n = 0;
    for (BOOL drawn = YES; drawn; n += drawn) {
        double y = row(w, n).y;
        drawn = NO;
        for (double x = w.frame.x + 170; x < w.frame.x + 250 && y < w.frame.y + w.frame.height - 60; x += 0.5)
            for (double dy = -6; dy <= 6; dy += 0.5)
                for (int i = 0; i < 3; i++)
                    drawn |= abs(pixel(x, y + dy)[i] - empty[i]) > 24;
    }
    CGContextRelease(c);
    return n;
}

/* While this file is there, half of a copy is made (shell/Files/Work.m). */
static const char *
hold_file(void)
{
    return [home stringByAppendingPathComponent:@"hold"].fileSystemRepresentation;
}

static void
hold(BOOL on)
{
    if (on)
        close(open(hold_file(), O_CREAT | O_WRONLY, 0600));
    else
        unlink(hold_file());
}

static void
drag(NSPoint a, NSPoint b, NSUInteger flags)
{
    post(FWS_EVENT_MOUSE_MOVED, a.x, a.y);
    post(FWS_EVENT_LEFT_DOWN, a.x, a.y);
    for (int i = 1; i <= 12; i++) {
        FWSEvent e = {.type = FWS_EVENT_LEFT_DRAGGED, .screen_x = a.x + (b.x - a.x) * i / 12, .screen_y = a.y + (b.y - a.y) * i / 12, .modifiers = flags};
        FWSPostEvent(&e);
        usleep(40000);
    }
    usleep(300000);
    if (picture_of_drag)
        picture(picture_of_drag);
    picture_of_drag = nil;
    FWSEvent e = {.type = FWS_EVENT_LEFT_UP, .screen_x = b.x, .screen_y = b.y, .modifiers = flags};
    FWSPostEvent(&e);
    usleep(300000);
}

/* An event for Finder, as apps send it: by its identifier. */
static BOOL
tell_finder(AEEventClass kind, AEEventID what, NSArray<NSString *> *paths)
{
    NSAppleEventDescriptor *to = [NSAppleEventDescriptor descriptorWithBundleIdentifier:@"com.apple.finder"], *list = [NSAppleEventDescriptor listDescriptor];
    NSAppleEventDescriptor *e = [NSAppleEventDescriptor appleEventWithEventClass:kind eventID:what targetDescriptor:to returnID:kAutoGenerateReturnID transactionID:kAnyTransactionID];
    for (NSString *p in paths)
        [list insertDescriptor:[NSAppleEventDescriptor descriptorWithFileURL:[NSURL fileURLWithPath:p]] atIndex:0];
    if (paths)
        [e setParamDescriptor:list forKeyword:keyDirectObject];
    NSError *error = nil;
    [e sendEventWithOptions:NSAppleEventSendWaitForReply timeout:10 error:&error];
    if (error)
        printf("(%s) ", error.description.UTF8String);
    return !error;
}

static NSString *
script(NSString *text)
{
    NSDictionary *error = nil;
    [[[NSAppleScript alloc] initWithSource:text] executeAndReturnError:&error];
    return error ? [NSString stringWithFormat:@"%@", error[NSAppleScriptErrorMessage]] : @"done";
}

static NSString *
tags(NSString *path)
{
    NSArray *t = nil;
    [[NSURL fileURLWithPath:at(path)] getResourceValue:&t forKey:NSURLTagNamesKey error:NULL];
    return [t componentsJoinedByString:@", "] ?: @"none";
}

static BOOL
tagged(NSString *path, NSString *with)
{
    return until(^BOOL { return [tags(path) isEqualToString:with]; });
}

/* What an app wrote it was asked to open. */
static NSString *
opened_since(void (^what)(void))
{
    NSString *path = [home stringByAppendingPathComponent:@"opened"];
    unlink(path.fileSystemRepresentation);
    what();
    until(^BOOL { return access(path.fileSystemRepresentation, R_OK) == 0; });
    return [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL] ?: @"nothing";
}

static int
windows(void)
{
    __block int n = 0;
    find(^BOOL(const FWSWindowInfo *x) {
        n += x->title[0] && x->frame.width > 400 && x->level == 0;
        return NO;
    }, NULL);
    return n;
}

/* An app the test has started: one of its home's, or the installed Files, which is found first where there is one. */
static BOOL
ours(NSRunningApplication *a)
{
    return [a.bundleURL.path containsString:home.lastPathComponent] ||
           ([a.bundleIdentifier isEqualToString:@"org.finch.Files"] && ![before containsObject:@(a.processIdentifier)]);
}

/* SERVER FILES.APP APPLEEVENTSD: all of it started but Files, which starts when it's asked for something. */
static void
start_files(char **argv)
{
    server = start_desktop(argv[1]);
    before = [NSSet setWithArray:[NSWorkspace.sharedWorkspace.runningApplications valueForKey:@"processIdentifier"]];
    if (!fsevents_host_beside(home.fileSystemRepresentation)) {
        printf("no fseventsd\n");
        exit(1);
    }
    char service[64];
    snprintf(service, sizeof service, "org.finch.test.appleeventsd.%d", getpid());
    setenv("FINCH_APPLEEVENTSD", service, 1);
    setenv("FINCH_FILES_HOLD", hold_file(), 1); /* (so that a copy can be watched) */
    char *ae[] = {argv[3], "--service", service, NULL};
    if (posix_spawn(&events, argv[3], NULL, NULL, ae, environ))
        exit(1);
    /* (launchd has the real one's name from the start; this one has to come up first) */
    const char *name = service;
    if (!until(^BOOL {
            mach_port_t port = MACH_PORT_NULL;
            BOOL there = bootstrap_look_up(bootstrap_port, name, &port) == 0;
            if (there)
                mach_port_deallocate(mach_task_self(), port);
            return there;
        }))
        exit(1);
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *apps = [home stringByAppendingPathComponent:@"Applications"];
    [fm createDirectoryAtPath:apps withIntermediateDirectories:YES attributes:nil error:NULL];
    [fm copyItemAtPath:@(argv[2]) toPath:[apps stringByAppendingPathComponent:@"Files.app"] error:NULL];
    NSString *reader = make_app(@"Reader"), *info = [reader stringByAppendingPathComponent:@"Contents/Info.plist"];
    NSMutableDictionary *plist = [NSMutableDictionary dictionaryWithContentsOfFile:info];
    plist[@"CFBundleDocumentTypes"] = @[ @{@"CFBundleTypeExtensions" : @[ @"finchnote" ], @"CFBundleTypeRole" : @"Editor", @"LSHandlerRank" : @"Owner"} ];
    [plist writeToFile:info atomically:YES];
    [fm moveItemAtPath:reader toPath:[apps stringByAppendingPathComponent:@"Reader.app"] error:NULL];

    NSString *writer = make_app(@"Writer");
    info = [writer stringByAppendingPathComponent:@"Contents/Info.plist"];
    plist = [NSMutableDictionary dictionaryWithContentsOfFile:info];
    plist[@"CFBundleDocumentTypes"] = @[ @{@"CFBundleTypeExtensions" : @[ @"finchnote" ], @"CFBundleTypeRole" : @"Editor", @"LSHandlerRank" : @"Alternate"} ];
    [plist writeToFile:info atomically:YES];
    [fm moveItemAtPath:writer toPath:[apps stringByAppendingPathComponent:@"Writer.app"] error:NULL];

    if (getenv("FINCH_TEST_NIGHT")) { /* (for pictures) */
        NSString *prefs = [home stringByAppendingPathComponent:@"Library/Preferences"];
        [fm createDirectoryAtPath:prefs withIntermediateDirectories:YES attributes:nil error:NULL];
        [@{@"AppleInterfaceStyle" : @"Dark"} writeToFile:[prefs stringByAppendingPathComponent:@".GlobalPreferences.plist"] atomically:YES];
    }
    docs = [home stringByAppendingPathComponent:@"Documents"];
    for (NSString *f in @[ @"Desktop", @"Downloads", @"Pictures" ])
        [fm createDirectoryAtPath:[home stringByAppendingPathComponent:f] withIntermediateDirectories:YES attributes:nil error:NULL];
}

static void
end_files(void)
{
    for (NSRunningApplication *a in NSWorkspace.sharedWorkspace.runningApplications)
        if (ours(a))
            kill(a.processIdentifier, SIGTERM);
    kill(server, SIGTERM);
    kill(events, SIGTERM);
    /* (hundreds of megabytes, with the copies) */
    usleep(300000);
    [NSFileManager.defaultManager removeItemAtPath:home error:NULL];
}
