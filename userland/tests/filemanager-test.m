/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Files, the file manager (userland/shell/Files): what a user does with the pointer and the keys,
 * told by what is on the disk afterwards; and what other apps ask of it (NSWorkspace's reveal and
 * opening of folders). All of it in a temporary home, on a headless window server.
 *
 *   finch-filemanager-test SERVER FILES.APP APPLEEVENTSD [FOLDER-FOR-PICTURES]
 */
#import "desktop-test.h"
#include <mach/mach.h>
#include <servers/bootstrap.h>
#include <sys/stat.h>

static NSString *docs, *picture_of_drag;
enum { HEADER = 28 };

/* An app of the test's: writes what it's asked to open into a file beside its bundle. */
@interface Opener : NSObject <NSApplicationDelegate>
@end
@implementation Opener
- (void)application:(NSApplication *)a openURLs:(NSArray<NSURL *> *)urls
{
    [[[urls valueForKey:@"lastPathComponent"] componentsJoinedByString:@" "]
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

/* Until the picture on the screen has stayed as it is for a while. */
static void
settle(void)
{
    NSData *last = nil;
    for (int i = 0, same = 0; i < 80 && same < 5; i++) {
        usleep(100000);
        CGImageRef im = FWSCopyScreenImage();
        NSData *now = im ? CFBridgingRelease(CGDataProviderCopyData(CGImageGetDataProvider(im))) : nil;
        CGImageRelease(im);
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

int
main(int argc, char **argv)
{
    @autoreleasepool {
        if ([NSBundle.mainBundle.bundleIdentifier hasPrefix:@"org.finch.desktoptest."])
            return app();
    }
    if (argc < 4)
        return 2;
    setvbuf(stdout, NULL, _IOLBF, 0);
    @autoreleasepool {
        folder = argc > 4 ? @(argv[4]) : nil;
        pid_t server = start_desktop(argv[1]);
        char service[64];
        snprintf(service, sizeof service, "org.finch.test.appleeventsd.%d", getpid());
        setenv("FINCH_APPLEEVENTSD", service, 1);
        setenv("FINCH_FILES_PAUSE", "25", 1); /* (so that a copy can be watched) */
        char *ae[] = {argv[3], "--service", service, NULL};
        pid_t events = 0;
        if (posix_spawn(&events, argv[3], NULL, NULL, ae, environ))
            return 1;
        /* (launchd has the real one's name from the start; this one has to come up first) */
        const char *name = service;
        if (!until(^BOOL {
                mach_port_t port = MACH_PORT_NULL;
                BOOL there = bootstrap_look_up(bootstrap_port, name, &port) == 0;
                if (there)
                    mach_port_deallocate(mach_task_self(), port);
                return there;
            }))
            return 1;
        NSFileManager *fm = NSFileManager.defaultManager;
        NSString *apps = [home stringByAppendingPathComponent:@"Applications"];
        [fm createDirectoryAtPath:apps withIntermediateDirectories:YES attributes:nil error:NULL];
        [fm copyItemAtPath:@(argv[2]) toPath:[apps stringByAppendingPathComponent:@"Files.app"] error:NULL];
        NSString *reader = make_app(@"Reader"), *info = [reader stringByAppendingPathComponent:@"Contents/Info.plist"];
        NSMutableDictionary *plist = [NSMutableDictionary dictionaryWithContentsOfFile:info];
        plist[@"CFBundleDocumentTypes"] = @[ @{@"CFBundleTypeExtensions" : @[ @"finchnote" ], @"CFBundleTypeRole" : @"Editor", @"LSHandlerRank" : @"Owner"} ];
        [plist writeToFile:info atomically:YES];
        [fm moveItemAtPath:reader toPath:[apps stringByAppendingPathComponent:@"Reader.app"] error:NULL];

        if (getenv("FINCH_TEST_NIGHT")) { /* (for pictures) */
            NSString *prefs = [home stringByAppendingPathComponent:@"Library/Preferences"];
            [fm createDirectoryAtPath:prefs withIntermediateDirectories:YES attributes:nil error:NULL];
            [@{@"AppleInterfaceStyle" : @"Dark"} writeToFile:[prefs stringByAppendingPathComponent:@".GlobalPreferences.plist"] atomically:YES];
        }
        docs = [home stringByAppendingPathComponent:@"Documents"];
        for (NSString *f in @[ @"Desktop", @"Downloads", @"Pictures" ])
            [fm createDirectoryAtPath:[home stringByAppendingPathComponent:f] withIntermediateDirectories:YES attributes:nil error:NULL];
        write_file(@"Drawings/plan.txt", @"a plan");
        write_file(@"Letters/first.txt", @"a letter");
        write_file(@"alpha.txt", @"alpha");
        write_file(@"beta.txt", @"beta");
        write_file(@"minutes.finchnote", @"minutes");

        NSWorkspace *ws = NSWorkspace.sharedWorkspace;
        printf("-- opening a folder\n");
        printf("a folder is opened: %d\n", [ws openURL:[NSURL fileURLWithPath:docs isDirectory:YES]]);
        printf("its window: %d\n", shown(@"Documents"));
        wait_active(@"Files", "then");
        settle();
        picture(@"2026-12-27-fieldwork-files-list.png");
        FWSWindowInfo w = window(@"Documents");
        NSString *trash = [home stringByAppendingPathComponent:@".Trash"];
        BOOL (^in_trash)(NSString *) = ^BOOL(NSString *n) { return [fm fileExistsAtPath:[trash stringByAppendingPathComponent:n]]; };

        printf("-- going into folders, and opening files\n");
        NSPoint p = row(w, 2); /* alpha, beta, Drawings, Letters, minutes */
        click(p.x, p.y);
        click(p.x, p.y);
        printf("a double click goes into the folder: %d\n", shown(@"Drawings"));
        press(126, NSUpArrowFunctionKey, CMD);
        printf("Command-Up goes back out: %d\n", shown(@"Documents"));
        settle();
        press(125, NSDownArrowFunctionKey, CMD);
        printf("where it came from is selected, and Command-Down goes in again: %d\n", shown(@"Drawings"));
        press(33, '[', CMD);
        printf("Command-[ goes back: %d\n", shown(@"Documents"));
        settle();
        type("min");
        settle();
        press(31, 'o', CMD);
        NSString *opened = [home stringByAppendingPathComponent:@"opened"];
        until(^BOOL { return [fm fileExistsAtPath:opened]; });
        printf("its default app opens a file: %s\n",
               ([NSString stringWithContentsOfFile:opened encoding:NSUTF8StringEncoding error:NULL] ?: @"no").UTF8String);

        printf("-- renaming\n");
        usleep(1100000); /* (what is typed next begins anew) */
        click(p.x, row(w, 0).y);
        settle();
        RETURN;
        type("agenda");
        picture(@"2026-12-27-fieldwork-files-rename.png");
        RETURN;
        printf("alpha.txt is agenda.txt: %d, alpha.txt is gone: %d, it says: %s\n", comes(@"agenda.txt"), !there(@"alpha.txt"), text_of(@"agenda.txt").UTF8String);
        settle();
        press(6, 'z', CMD);
        printf("undone: %d %d\n", comes(@"alpha.txt"), !there(@"agenda.txt"));
        settle();
        press(6, 'z', CMD | SHIFT);
        printf("redone: %d %d\n", comes(@"agenda.txt"), !there(@"alpha.txt"));
        settle();
        RETURN;
        type("no");
        ESCAPE;
        settle();
        printf("Escape leaves it: %d %d\n", there(@"agenda.txt"), !there(@"no.txt"));
        RETURN;
        type("beta");
        RETURN;
        printf("a name that is taken: says so %d", asks());
        picture(@"2026-12-27-fieldwork-files-taken.png");
        RETURN;
        settle();
        printf(", and both are as they were: %s, %s\n", text_of(@"agenda.txt").UTF8String, text_of(@"beta.txt").UTF8String);

        printf("-- a new folder, and moving\n");
        press(45, 'n', CMD | SHIFT);
        comes(@"New Folder");
        settle();
        type("Archive");
        RETURN;
        printf("a new folder is named at once: %d %d\n", comes(@"Archive"), !there(@"New Folder"));
        settle();
        /* agenda, Archive, beta, Drawings, Letters, minutes */
        picture_of_drag = @"2026-12-27-fieldwork-files-drag.png";
        drag(row(w, 2), row(w, 1), 0);
        printf("beta.txt is dragged into it: %d %d\n", comes(@"Archive/beta.txt"), !there(@"beta.txt"));
        settle();
        press(6, 'z', CMD);
        printf("undone: %d %d\n", comes(@"beta.txt"), !there(@"Archive/beta.txt"));
        settle();
        drag(row(w, 2), row(w, 1), OPT);
        printf("with Option it's copied: %d %d\n", comes(@"Archive/beta.txt"), there(@"beta.txt"));
        settle();
        click(p.x, row(w, 0).y);
        press(125, NSDownArrowFunctionKey, SHIFT);
        press(125, NSDownArrowFunctionKey, SHIFT);
        usleep(200000);
        drag(row(w, 2), row(w, 4), 0);
        printf("three are dragged together: %d %d %d\n", comes(@"Letters/agenda.txt"), comes(@"Letters/beta.txt"), comes(@"Letters/Archive/beta.txt"));
        settle();
        press(6, 'z', CMD);
        printf("and are back with one undo: %d %d %d\n", comes(@"agenda.txt"), comes(@"beta.txt"), comes(@"Archive/beta.txt"));
        settle();

        printf("-- copying\n");
        click(p.x, row(w, 2).y);
        press(8, 'c', CMD);
        click(p.x, row(w, 1).y);
        press(125, NSDownArrowFunctionKey, CMD);
        shown(@"Archive");
        settle();
        write_file(@"beta.txt", @"a newer beta");
        press(9, 'v', CMD);
        printf("a name that is taken is asked about: %d\n", asks());
        picture(@"2026-12-27-fieldwork-files-ask.png");
        RETURN;
        printf("both are kept: %d, %s and %s\n", comes(@"Archive/beta 2.txt"), text_of(@"Archive/beta.txt").UTF8String, text_of(@"Archive/beta 2.txt").UTF8String);
        settle();
        press(2, 'd', CMD);
        printf("a duplicate: %d\n", comes(@"Archive/beta 2 copy.txt"));
        settle();

        printf("-- the Trash\n");
        press(51, NSDeleteCharacter, CMD);
        printf("Command-Backspace: %d %d\n", goes(@"Archive/beta 2 copy.txt"), in_trash(@"beta 2 copy.txt"));
        settle();
        press(6, 'z', CMD);
        printf("undone: %d %d\n", comes(@"Archive/beta 2 copy.txt"), !in_trash(@"beta 2 copy.txt"));
        settle();
        press(51, NSDeleteCharacter, CMD);
        goes(@"Archive/beta 2 copy.txt");
        settle();
        press(51, NSDeleteCharacter, CMD | SHIFT);
        printf("emptying it is asked about: %d", asks());
        ESCAPE;
        settle();
        printf(", and Escape empties nothing: %d\n", in_trash(@"beta 2 copy.txt"));
        press(51, NSDeleteCharacter, CMD | SHIFT);
        asks();
        RETURN;
        printf("then it's empty: %d\n", until(^BOOL { return !in_trash(@"beta 2 copy.txt"); }));
        settle();

        printf("-- looking\n");
        press(4, 'h', CMD | SHIFT);
        shown(@"Home");
        press(3, 'f', CMD);
        type("plan");
        settle();
        picture(@"2026-12-27-fieldwork-files-search.png");
        RETURN;
        settle();
        press(2, 'd', CMD);
        printf("a file two folders down is found, and duplicated where it is: %d\n", comes(@"Drawings/plan copy.txt"));
        settle();
        press(34, 'i', CMD);
        __block FWSWindowInfo about = {0};
        BOOL info_shown = until(^BOOL { return find(^BOOL(const FWSWindowInfo *x) { return strstr(x->title, " Info") != NULL; }, &about); });
        printf("Get Info: %d %s\n", info_shown, about.title);
        settle();
        picture(@"2026-12-27-fieldwork-files-info.png");
        press(13, 'w', CMD);
        settle();
        ESCAPE;

        printf("-- for other apps\n");
        [ws activateFileViewerSelectingURLs:@[ [NSURL fileURLWithPath:at(@"Letters/first.txt")] ]];
        printf("a file is revealed: its folder is shown %d", shown(@"Letters"));
        settle();
        press(2, 'd', CMD);
        printf(", and it is what's selected: %d\n", comes(@"Letters/first copy.txt"));
        printf("a file that isn't there: %d\n", [ws selectFile:at(@"nothing") inFileViewerRootedAtPath:@""]);
        printf("a folder without a file: %d", [ws selectFile:nil inFileViewerRootedAtPath:at(@"Drawings")]);
        printf(", its window: %d\n", shown(@"Drawings"));
        settle();

        printf("-- work that takes time\n");
        press(31, 'o', CMD | SHIFT);
        shown(@"Documents");
        int film = open(at(@"film.data").fileSystemRepresentation, O_CREAT | O_WRONLY, 0644);
        ftruncate(film, 128 << 20);
        close(film);
        [ws selectFile:at(@"film.data") inFileViewerRootedAtPath:@""];
        settle();
        BOOL (^half)(void) = ^BOOL {
            for (NSString *n in [fm contentsOfDirectoryAtPath:docs error:NULL])
                if ([n hasPrefix:@".Files-"])
                    return YES;
            return NO;
        };
        press(2, 'd', CMD);
        BOOL began = until(half);
        usleep(700000);
        printf("a copy grows under another name: %d %d\n", began, !there(@"film copy.data"));
        picture(@"2026-12-27-fieldwork-files-copying.png");
        printf("and has its own when it's whole: %d, %lld bytes, none left over: %d\n", comes(@"film copy.data"),
               [fm attributesOfItemAtPath:at(@"film copy.data") error:NULL].fileSize, !half());
        settle();
        press(2, 'd', CMD);
        until(half);
        usleep(600000);
        w = window(@"Documents");
        click(w.frame.x + w.frame.width - 42, w.frame.y + w.frame.height - 28 - 17);
        BOOL cleared = until(^BOOL { return !half(); });
        settle();
        printf("one that is stopped leaves nothing: %d %d\n", cleared, !there(@"film copy 2.data"));

        printf("-- putting back, places, Quick Look\n");
        press(51, NSDeleteCharacter, CMD);
        goes(@"film copy.data");
        settle();
        [ws selectFile:[trash stringByAppendingPathComponent:@"film copy.data"] inFileViewerRootedAtPath:@""];
        printf("the Trash is shown: %d\n", shown(@"Trash"));
        settle();
        picture(@"2026-12-27-fieldwork-files-trash.png");
        press(51, NSDeleteCharacter, CMD);
        printf("in it Command-Backspace puts back: %d %d\n", comes(@"film copy.data"), !in_trash(@"film copy.data"));
        [ws selectFile:at(@"beta.txt") inFileViewerRootedAtPath:@""];
        shown(@"Documents");
        settle();
        w = window(@"Documents");
        /* agenda, Archive, beta: dropped on Desktop, the second of the places */
        drag(row(w, 2), NSMakePoint(w.frame.x + 80, w.frame.y + 52 + 67), 0);
        NSString *moved = [home stringByAppendingPathComponent:@"Desktop/beta.txt"];
        printf("dropped on a place: %d %d\n", until(^BOOL { return [fm fileExistsAtPath:moved]; }), !there(@"beta.txt"));
        settle();
        [ws selectFile:at(@"agenda.txt") inFileViewerRootedAtPath:@""];
        settle();
        press(49, ' ', 0);
        printf("Space looks into a file: %d\n", shown(@"agenda.txt"));
        settle();
        picture(@"2026-12-27-fieldwork-files-quicklook.png");
        press(49, ' ', 0);
        printf("and again closes it: %d\n", closed(@"agenda.txt"));
        settle();

        printf("-- icons\n");
        press(4, 'h', CMD | SHIFT);
        shown(@"Home");
        press(18, '1', CMD);
        settle();
        press(124, NSRightArrowFunctionKey, 0);
        press(124, NSRightArrowFunctionKey, 0);
        press(124, NSRightArrowFunctionKey, 0);
        settle();
        picture(@"2026-12-27-fieldwork-files-icons.png");
        press(125, NSDownArrowFunctionKey, CMD);
        printf("the arrow keys choose, and Command-Down opens: %d\n", shown(@"Desktop"));
        for (NSRunningApplication *a in ws.runningApplications)
            if ([a.bundleURL.path containsString:home.lastPathComponent])
                kill(a.processIdentifier, SIGTERM);
        kill(server, SIGTERM);
        kill(events, SIGTERM);
        /* (hundreds of megabytes, with the copies) */
        usleep(300000);
        [fm removeItemAtPath:home error:NULL];
    }
    return 0;
}
