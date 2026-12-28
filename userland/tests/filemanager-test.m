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
#include <sys/xattr.h>

static NSString *docs, *picture_of_drag;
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

        printf("-- asked for as Finder\n");
        NSURL *finder = [ws URLForApplicationWithBundleIdentifier:@"com.apple.finder"];
        printf("its identifier: %s, its name: %s\n", finder.lastPathComponent.UTF8String, [ws fullPathForApplication:@"Finder"].lastPathComponent.UTF8String);
        if (![finder.path containsString:home.lastPathComponent]) /* (never the Mac's own) */
            return 1;
        printf("it is running: %lu\n", (unsigned long)[NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.apple.finder"].count);
        printf("reveal: %d", tell_finder(kAEMiscStandards, kAEMakeObjectsVisible, @[ at(@"Letters/first.txt") ]));
        printf(" %d", shown(@"Letters"));
        settle();
        press(2, 'd', CMD);
        printf(", and it is what's selected: %d\n", comes(@"Letters/first copy 2.txt"));
        settle();
        printf("select: %d", tell_finder(kAEMiscStandards, kAESelect, @[ at(@"Drawings/plan.txt") ]));
        printf(" %d", shown(@"Drawings"));
        settle();
        press(2, 'd', CMD);
        printf(", and it is what's selected: %d\n", comes(@"Drawings/plan copy 2.txt"));
        settle();
        printf("open, a folder: %d", tell_finder(kCoreEventClass, kAEOpenDocuments, @[ [home stringByAppendingPathComponent:@"Pictures"] ]));
        printf(" %d\n", shown(@"Pictures"));
        settle();
        printf("open, a document: %s\n", opened_since(^{ tell_finder(kCoreEventClass, kAEOpenDocuments, @[ at(@"minutes.finchnote") ]); }).UTF8String);
        [[NSRunningApplication runningApplicationsWithBundleIdentifier:@"org.finch.desktoptest.Reader"].firstObject activateWithOptions:0];
        wait_active(@"Reader", "then");
        printf("activate: %d\n", tell_finder(kAEMiscStandards, kAEActivate, nil));
        wait_active(@"Files", "then");
        printf("a script: %s", script([NSString stringWithFormat:@"tell application \"Finder\"\nactivate\nreveal POSIX file \"%@\"\nend tell", at(@"Archive/beta.txt")]).UTF8String);
        printf(" %d\n", shown(@"Archive"));
        settle();

        printf("-- going to a folder by its path\n");
        press(5, 'g', CMD | SHIFT);
        printf("a path is asked for: %d\n", asks());
        type("~/Doc");
        press(48, '\t', 0);
        type("le");
        usleep(200000);
        picture(@"2026-12-28-fieldwork-files-go-to.png");
        press(48, '\t', 0);
        RETURN;
        printf("completed with Tab: %d\n", shown(@"Letters"));
        settle();
        press(5, 'g', CMD | SHIFT);
        asks();
        type("nowhere");
        RETURN;
        settle();
        picture(@"2026-12-28-fieldwork-files-go-to-nothing.png");
        printf("one that isn't there leaves it open: %d", asks());
        for (int i = 0; i < 7; i++)
            press(51, 0x7f, 0);
        type("../Drawings/plan.txt");
        RETURN;
        printf(", and one from here to a file: %d", shown(@"Drawings"));
        settle();
        press(2, 'd', CMD);
        printf(", which is selected: %d\n", comes(@"Drawings/plan copy 3.txt"));
        settle();

        printf("-- tabs\n");
        for (int i = 0; i < 20 && windows(); i++) {
            press(13, 'w', CMD);
            settle();
        }
        [ws openURL:[NSURL fileURLWithPath:docs isDirectory:YES]];
        shown(@"Documents");
        settle();
        press(17, 't', CMD);
        settle();
        printf("a new tab, and still one window: %d\n", windows());
        press(4, 'h', CMD | SHIFT);
        printf("it goes its own way: %d\n", shown(@"Home"));
        settle();
        picture(@"2026-12-28-fieldwork-files-tabs.png");
        press(48, '\t', NSEventModifierFlagControl);
        printf("Control-Tab: %d", shown(@"Documents"));
        press(48, 0x19, NSEventModifierFlagControl | SHIFT);
        printf(", and with Shift: %d\n", shown(@"Home"));
        settle();
        w = window(@"Home");
        click(w.frame.x + 120, w.frame.y + 52 + 14);
        printf("a click on a tab: %d\n", shown(@"Documents"));
        settle();
        click(w.frame.x + 220 + 220 + 14, w.frame.y + 52 + 14);
        settle();
        picture(@"2026-12-28-fieldwork-files-tabs-three.png");
        press(2, 'd', CMD | SHIFT);
        printf("a third by the plus: %d", shown(@"Desktop"));
        press(48, 0x19, NSEventModifierFlagControl | SHIFT);
        printf(", after the second: %d", shown(@"Home"));
        settle();
        press(13, 'w', CMD);
        settle();
        printf(", which closes: %d", shown(@"Desktop"));
        press(13, 'w', CMD);
        printf(" %d, one window: %d\n", shown(@"Documents"), windows());
        settle();
        picture(@"2026-12-28-fieldwork-files-tabs-closed.png");

        printf("-- tags\n");
        [ws selectFile:at(@"agenda.txt") inFileViewerRootedAtPath:@""];
        shown(@"Documents");
        settle();
        w = window(@"Documents");
        p = row(w, 0);
        void (^menu)(const char *) = ^(const char *name) {
            post(FWS_EVENT_RIGHT_DOWN, p.x, p.y);
            post(FWS_EVENT_RIGHT_UP, p.x, p.y);
            usleep(400000);
            type("tags");
            press(124, NSRightArrowFunctionKey, 0);
            usleep(300000);
            type(name);
        };
        menu("red");
        picture(@"2026-12-28-fieldwork-files-tag-menu.png");
        RETURN;
        printf("a tag from the menu: %d", tagged(@"agenda.txt", @"Red"));
        settle();
        menu("edit");
        RETURN;
        printf(", and typed: %d", asks());
        type(", gre");
        press(48, '\t', 0);
        RETURN;
        settle();
        printf(" %s\n", tags(@"agenda.txt").UTF8String);
        picture(@"2026-12-28-fieldwork-files-tags.png");
        menu("red");
        RETURN;
        settle();
        printf("the same again takes it away: %s\n", tags(@"agenda.txt").UTF8String);

        printf("-- the app that opens a file\n");
        [ws selectFile:at(@"minutes.finchnote") inFileViewerRootedAtPath:@""];
        settle();
        press(34, 'i', CMD);
        shown(@"minutes.finchnote Info");
        settle();
        picture(@"2026-12-28-fieldwork-files-info.png");
        write_file(@"other.finchnote", @"another");
        w = window(@"minutes.finchnote Info");
        /* the pop-up is the sixth row; the button for all is under it */
        click(w.frame.x + 210, w.frame.y + 32 + 92 + 5 * 22 + 15);
        usleep(300000);
        DOWN;
        RETURN;
        settle();
        BOOL (^noted)(void) = ^BOOL { return getxattr(at(@"minutes.finchnote").fileSystemRepresentation, "com.apple.LaunchServices.OpenWith", NULL, 0, 0, 0) > 0; };
        printf("chosen for this one: %d\n", until(noted));
        NSURL *one = [NSURL fileURLWithPath:at(@"minutes.finchnote")], *other = [NSURL fileURLWithPath:at(@"other.finchnote")];
        printf("%s\n", opened_since(^{ [ws openURL:one]; }).UTF8String);
        printf("%s\n", opened_since(^{ [ws openURL:other]; }).UTF8String);
        [ws selectFile:at(@"minutes.finchnote") inFileViewerRootedAtPath:@""];
        wait_active(@"Files", "then");
        settle();
        press(34, 'i', CMD);
        settle();
        click(w.frame.x + 210, w.frame.y + 32 + 92 + 6 * 22 + 23);
        printf("for all like it: %d\n", until(^BOOL { return !noted(); }));
        printf("%s\n", opened_since(^{ [ws openURL:one]; }).UTF8String);
        printf("%s\n", opened_since(^{ [ws openURL:other]; }).UTF8String);

        printf("-- a copy cut short with the app\n");
        [ws selectFile:at(@"film.data") inFileViewerRootedAtPath:@""];
        wait_active(@"Files", "then");
        settle();
        press(2, 'd', CMD);
        printf("a copy grows: %d", until(half));
        usleep(300000);
        for (NSRunningApplication *a in [NSRunningApplication runningApplicationsWithBundleIdentifier:@"org.finch.Files"])
            if ([a.bundleURL.path containsString:home.lastPathComponent])
                kill(a.processIdentifier, SIGKILL);
        closed(@"Documents");
        printf(", and is still there when Files is killed: %d\n", half());
        [ws openURL:[NSURL fileURLWithPath:docs isDirectory:YES]];
        shown(@"Documents");
        printf("the next Files clears it away: %d, and leaves the original: %d\n", until(^BOOL { return !half(); }), there(@"film.data"));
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
