/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-appkit-secure-window-test: a password typed into a secure text field, on Finch's window
 * server. What's on the screen doesn't depend on what was typed; the field gives its
 * text to no pasteboard and no accessibility client; secure event input is on while it has the
 * keyboard, for the whole system to see, and off when it hasn't. Finch-only: compare with
 * appkit-secure-window-test.expected.
 *
 *   finch-appkit-secure-window-test SERVER
 */
#import <AppKit/AppKit.h>
#include <signal.h>
#include <spawn.h>
#include <sys/wait.h>
#include "../WindowServer/FinchWSProtocol.h"

extern char **environ;
bool FWSConnect(void);
void FWSPostEvent(const FWSEvent *e);
bool FWSGetInputState(FWSInputState *out);
CGImageRef FWSCopyScreenImage(void);
void FWSSetCursorVisible(bool v);

static void
pump(double seconds)
{
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:seconds];
    NSEvent *e;
    while ((e = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:until inMode:NSDefaultRunLoopMode dequeue:YES]))
        [NSApp sendEvent:e];
    [NSApp updateWindows];
}

static void
type(NSString *text, uint64_t modifiers)
{
    for (NSUInteger i = 0; i < [text length]; i++) {
        FWSEvent e = {.type = FWS_EVENT_KEY_DOWN, .key_code = 0, .modifiers = modifiers, .length = 1};
        e.characters[0] = e.unmodified[0] = [text characterAtIndex:i];
        FWSPostEvent(&e);
        e.type = FWS_EVENT_KEY_UP;
        FWSPostEvent(&e);
    }
    pump(0.3);
}

static bool
secure(void)
{
    FWSInputState s;
    return FWSGetInputState(&s) && (s.flags & FWS_INPUT_SECURE);
}

/* The screen, with the insertion point's blinking kept out of it: everything is selected. */
static NSData *
picture(NSTextField *field)
{
    [[field currentEditor] selectAll:nil];
    pump(0.3);
    CGImageRef im = FWSCopyScreenImage();
    NSData *d = CFBridgingRelease(CGDataProviderCopyData(CGImageGetDataProvider(im)));
    CGImageRelease(im);
    return d;
}

int
main(int argc, char **argv)
{
    @autoreleasepool {
        if (argc < 2)
            return 2;
        char path[64];
        snprintf(path, sizeof path, "/tmp/fws-secure.%d", getpid());
        setenv(FWS_SOCKET_ENV, path, 1);
        char *args[] = {argv[1], "--headless", "--size", "500x300", "--scale", "2", NULL};
        pid_t server;
        posix_spawn_file_actions_t quiet;
        posix_spawn_file_actions_init(&quiet);
        posix_spawn_file_actions_addopen(&quiet, 2, "/dev/null", 1, 0);
        if (posix_spawn(&server, argv[1], &quiet, NULL, args, environ) != 0)
            return 1;
        for (int i = 0; i < 100 && !FWSConnect(); i++)
            usleep(50000);
        FWSSetCursorVisible(false);
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        [NSApp finishLaunching];

        NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(50, 50, 400, 200) styleMask:NSWindowStyleMaskTitled
                                                    backing:NSBackingStoreBuffered defer:NO];
        [w setReleasedWhenClosed:NO];
        NSTextField *name = [[NSTextField alloc] initWithFrame:NSMakeRect(20, 120, 300, 24)];
        NSSecureTextField *field = [[NSSecureTextField alloc] initWithFrame:NSMakeRect(20, 80, 300, 24)];
        [[w contentView] addSubview:name];
        [[w contentView] addSubview:field];
        [w makeKeyAndOrderFront:nil];
        [w makeFirstResponder:name];
        pump(0.3);
        printf("a plain field: secure input %d\n", secure());
        type(@"robin", 0);
        [w makeFirstResponder:field];
        pump(0.1);
        printf("the password's: secure input %d, plain editor kept %d\n", secure(), [w fieldEditor:NO forObject:name] != [field currentEditor]);
        type(@"iiii iiii", 0);
        printf("typed: %s, name %s\n", [[field stringValue] UTF8String], [[name stringValue] UTF8String]);
        NSData *thin = picture(field);
        type(@"WW.WMMWm\u00e9", 0);
        printf("typed: %s\n", [[field stringValue] UTF8String]);
        NSData *wide = picture(field);
        printf("the screen is the same: %d\n", [thin isEqual:wide]);
        type(@"abc", 0);
        printf("fewer characters look different: %d\n", ![picture(field) isEqual:thin]);

        NSTextView *editor = (NSTextView *)[field currentEditor];
        NSPasteboard *board = [NSPasteboard pasteboardWithUniqueName];
        [board declareTypes:@[ NSPasteboardTypeString ] owner:nil];
        printf("writes to a pasteboard: %d %d, types %lu\n", [editor writeSelectionToPasteboard:board type:NSPasteboardTypeString],
               [editor writeSelectionToPasteboard:board types:@[ NSPasteboardTypeString ]], (unsigned long)[[editor writablePasteboardTypes] count]);
        printf("  what's there: %s\n", [[board stringForType:NSPasteboardTypeString] ?: @"nothing" UTF8String]);
        [board releaseGlobally];
        for (NSString *a in @[ @"copy:", @"cut:", @"startSpeaking:", @"selectAll:" ]) {
            NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:@"" action:NSSelectorFromString(a) keyEquivalent:@""];
            printf("  %s %d\n", [a UTF8String], [editor validateMenuItem:item]);
        }
        printf("accessibility: editor %s, cell %s, label %s\n", [[[editor accessibilityValue] description] UTF8String],
               [[[[field cell] accessibilityValue] description] UTF8String], [[[field cell] accessibilityLabel] ?: @"none" UTF8String]);
        [editor setSelectedRange:[editor selectionRangeForProposedRange:NSMakeRange(1, 0) granularity:NSSelectByWord]];
        printf("a word: %s\n", [NSStringFromRange([editor selectedRange]) UTF8String]);

        [w makeFirstResponder:name];
        pump(0.1);
        printf("back in the plain field: secure input %d, password %s\n", secure(), [[field stringValue] UTF8String]);
        type(@"x", 0);
        printf("  which types in the clear: %s\n", [[name stringValue] UTF8String]);
        [w makeFirstResponder:field];
        pump(0.1);
        printf("again: %d\n", secure());
        [w close];
        pump(0.1);
        printf("the window closed: %d\n", secure());
        kill(server, SIGTERM);
        waitpid(server, NULL, 0);
        unlink(path);
    }
    return 0;
}
