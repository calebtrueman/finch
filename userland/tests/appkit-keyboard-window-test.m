/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-appkit-keyboard-window-test: typing with the keyboard layouts (userland/KeyLayouts), on a headless
 * window server of the test's own and with a temporary home. Keys are posted by their codes alone, so what
 * they type is the server's to say; dead keys are combined in a text view, a password field and a view
 * that isn't a text input client; Text Input Sources and NSTextInputContext choose the layout.
 * Finch-only: compare with appkit-keyboard-window-test.expected.
 *
 *   finch-appkit-keyboard-window-test SERVER
 */
#import "desktop-test.h"
#import <Carbon/Carbon.h>

static void
pump(double seconds)
{
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:seconds];
    NSEvent *e;
    while ((e = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:end inMode:NSDefaultRunLoopMode dequeue:YES]))
        [NSApp sendEvent:e];
}

static int seen; /* the key downs that have come */

/* A key by its code, once it has been dealt with. */
static void
press(uint32_t code, uint64_t modifiers)
{
    int before = seen;
    FWSEvent e = {.type = FWS_EVENT_KEY_DOWN, .key_code = code, .modifiers = modifiers, .length = FWS_KEY_BY_LAYOUT};
    if (code == 36 || code == 51 || code == 123) { /* (which are nobody's layout's) */
        e.length = 1;
        e.characters[0] = e.unmodified[0] = code == 36 ? '\r' : code == 51 ? 0x7f : NSLeftArrowFunctionKey;
    }
    FWSPostEvent(&e);
    e.type = FWS_EVENT_KEY_UP;
    FWSPostEvent(&e);
    for (int i = 0; i < 500 && seen == before; i++)
        pump(0.01);
    pump(0.02);
}

/* A view that takes text, and no marked text. */
@interface Plain : NSView
@property (strong) NSMutableString *text;
@end
@implementation Plain
- (BOOL)acceptsFirstResponder { return YES; }
- (void)keyDown:(NSEvent *)event { [self interpretKeyEvents:@[ event ]]; }
- (void)insertText:(id)s { [_text appendString:s]; }
- (void)doCommandBySelector:(SEL)c { [_text appendFormat:@"<%@>", NSStringFromSelector(c)]; }
@end

@interface Chooser : NSObject
@property int chosen;
@end
@implementation Chooser
- (void)choose:(id)sender { _chosen++; }
@end

static NSTextView *view;

static void
say(const char *what)
{
    printf("%s: \"%s\"", what, view.string.UTF8String);
    if (view.hasMarkedText)
        printf(", marked %s", NSStringFromRange(view.markedRange).UTF8String);
    printf("\n");
}

static void
start_again(void)
{
    [view unmarkText];
    view.string = @"";
}

static TISInputSourceRef
source(NSString *name)
{
    NSDictionary *d = @{(__bridge id)kTISPropertyInputSourceID : [@"com.apple.keylayout." stringByAppendingString:name]};
    NSArray *all = CFBridgingRelease(TISCreateInputSourceList((__bridge CFDictionaryRef)d, true));
    return all.count ? (TISInputSourceRef)CFBridgingRetain(all[0]) : NULL;
}

static NSString *
current(void)
{
    TISInputSourceRef s = TISCopyCurrentKeyboardLayoutInputSource();
    NSString *name = (__bridge NSString *)TISGetInputSourceProperty(s, kTISPropertyLocalizedName);
    CFRelease(s);
    return name;
}

static void
choose(NSString *name)
{
    TISInputSourceRef s = source(name);
    OSStatus enabled = TISEnableInputSource(s), selected = TISSelectInputSource(s);
    printf("%s: enabled %d, selected %d, now %s\n", name.UTF8String, (int)enabled, (int)selected, current().UTF8String);
    pump(0.1);
    CFRelease(s);
}

int
main(int argc, char **argv)
{
    @autoreleasepool {
        if (argc < 2)
            return 2;
        setvbuf(stdout, NULL, _IOLBF, 0);
        pid_t server = start_desktop(argv[1]);
        /* (settings of its own, or the computer's would be there for it) */
        NSString *settings = [home stringByAppendingPathComponent:@"Library/Preferences/com.apple.HIToolbox.plist"];
        [@{@"AppleCurrentKeyboardLayoutInputSourceID" : @"com.apple.keylayout.US",
           @"AppleEnabledInputSources" : @[ @{@"InputSourceKind" : @"Keyboard Layout", @"KeyboardLayout Name" : @"U.S."} ]}
            writeToFile:settings atomically:YES];
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        [NSApp finishLaunching];
        Chooser *chooser = [Chooser new];
        NSMenu *bar = [NSMenu new], *edit = [[NSMenu alloc] initWithTitle:@"Edit"];
        [bar addItemWithTitle:@"Edit" action:nil keyEquivalent:@""].submenu = edit;
        [edit addItemWithTitle:@"Choose" action:@selector(choose:) keyEquivalent:@"a"].target = chooser;
        NSApp.mainMenu = bar;
        NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(200, 200, 500, 300) styleMask:NSWindowStyleMaskTitled
                                                    backing:NSBackingStoreBuffered defer:NO];
        view = [[NSTextView alloc] initWithFrame:NSMakeRect(0, 100, 500, 200)];
        view.automaticQuoteSubstitutionEnabled = view.automaticDashSubstitutionEnabled = NO;
        NSSecureTextField *secret = [[NSSecureTextField alloc] initWithFrame:NSMakeRect(20, 60, 200, 24)];
        Plain *plain = [[Plain alloc] initWithFrame:NSMakeRect(20, 10, 200, 24)];
        plain.text = [NSMutableString string];
        for (NSView *v in @[ view, secret, plain ])
            [w.contentView addSubview:v];
        [w makeKeyAndOrderFront:nil];
        [w makeFirstResponder:view];
        [NSApp activateIgnoringOtherApps:YES];
        __block NSString *last = @"";
        [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent *(NSEvent *e) {
          seen++;
          last = [NSString stringWithFormat:@"\"%@\", ignoring modifiers \"%@\"", e.characters, e.charactersIgnoringModifiers];
          return e;
        }];
        __block int told = 0;
        [NSNotificationCenter.defaultCenter addObserverForName:NSTextInputContextKeyboardSelectionDidChangeNotification object:nil queue:nil
                                                    usingBlock:^(NSNotification *n) { told++; }];
        for (int i = 0; i < 200 && !w.isKeyWindow; i++)
            pump(0.02);

        const uint64_t shift = NSEventModifierFlagShift, option = NSEventModifierFlagOption, command = NSEventModifierFlagCommand;
        static const uint32_t row[] = {12, 13, 14, 15, 17, 16};
        NSArray *enabled = CFBridgingRelease(TISCreateInputSourceList(NULL, false)), *all = CFBridgingRelease(TISCreateInputSourceList(NULL, true));
        printf("at first: %s, %lu enabled of %lu\n", current().UTF8String, enabled.count, all.count);
        TISInputSourceRef french = source(@"French");
        printf("one that isn't enabled can't be selected: %d\n", TISSelectInputSource(french) != noErr);
        for (int i = 0; i < 6; i++)
            press(row[i], 0);
        say("the top row");
        start_again();
        press(14, option);
        printf("Option-E is a dead key: %s\n", last.UTF8String);
        say("it waits");
        press(14, 0);
        say("then E");
        press(14, option), press(38, shift);
        say("an accent and a J, which are two characters");

        choose(@"French");
        printf("the app was told %d time, its context has %s of %s\n", told, view.inputContext.selectedKeyboardInputSource.UTF8String,
               [view.inputContext.keyboardInputSources componentsJoinedByString:@" "].UTF8String);
        start_again();
        for (int i = 0; i < 6; i++)
            press(row[i], i ? 0 : shift);
        press(18, 0), press(19, 0), press(18, shift), press(19, shift), press(41, 0);
        say("the same keys, and two digits plain and with Shift");
        start_again();
        press(33, 0);
        printf("the circumflex key: %s\n", last.UTF8String);
        say("it waits");
        press(14, 0);
        say("then E");
        press(33, shift), press(34, shift);
        say("a diaeresis, and a capital I");
        press(33, 0), press(0, 0);
        say("a circumflex and a Q, which don't combine");
        start_again();
        press(33, 0), press(33, 0);
        say("a circumflex twice");
        press(49, 0);
        say("and the space bar");
        start_again();
        press(14, 0), press(33, 0), press(51, 0);
        say("a circumflex that is deleted");
        press(33, 0), press(123, 0), press(14, 0);
        say("one that an arrow key ends");
        start_again();
        press(33, 0);
        [w makeFirstResponder:plain];
        press(14, 0), press(33, 0);
        printf("another view, where nothing waits: \"%s\"\n", plain.text.UTF8String);
        press(14, 0), press(33, 0), press(36, 0);
        printf("then accents without marked text: \"%s\"\n", plain.text.UTF8String);
        [w makeFirstResponder:secret];
        pump(0.1);
        press(33, 0);
        printf("a password field shows nothing of a dead key: marked %d, \"%s\"\n", [(NSTextView *)secret.currentEditor hasMarkedText],
               secret.stringValue.UTF8String);
        press(14, 0);
        printf("and has its letter: %d\n", [secret.stringValue isEqualToString:@"ê"]);
        [w makeFirstResponder:view];
        pump(0.1);
        press(12, command);
        printf("Command with the A key: %d\n", chooser.chosen);
        press(0, command);
        printf("and where a U.S. keyboard has it: %d\n", chooser.chosen);

        start_again();
        CGEventRef e = CGEventCreateKeyboardEvent(NULL, 12, true);
        UniChar c[4];
        UniCharCount n = 0;
        CGEventKeyboardGetUnicodeString(e, 4, &n, c);
        printf("a Quartz key event is the layout's: %lu %04x\n", (unsigned long)n, n ? c[0] : 0);
        CGEventSetFlags(e, kCGEventFlagMaskShift);
        CGEventPost(kCGHIDEventTap, e);
        CGEventSetFlags(e, 0);
        const UniChar own[] = {0x3a9};
        CGEventKeyboardSetUnicodeString(e, 1, own);
        CGEventPost(kCGHIDEventTap, e);
        for (int i = 0; i < 200 && view.string.length < 2; i++)
            pump(0.02);
        say("posted with Shift, and with a character of its own");
        CFRelease(e);

        choose(@"German");
        start_again();
        press(16, 0), press(6, 0), press(33, 0), press(27, 0), press(24, 0), press(14, 0), press(37, option);
        say("Z, Y, umlaut, sharp S, an acute E and the at sign");
        choose(@"Spanish-ISO");
        choose(@"Dvorak");
        start_again();
        for (int i = 0; i < 6; i++)
            press(row[i], 0);
        say("the top row");
        view.inputContext.selectedKeyboardInputSource = @"com.apple.keylayout.US";
        printf("chosen by the context: %s\n", current().UTF8String);
        enabled = CFBridgingRelease(TISCreateInputSourceList(NULL, false));
        printf("enabled now: %lu\n", enabled.count);
        TISInputSourceRef us = source(@"US");
        OSStatus off = TISDisableInputSource(us);
        printf("the current one disabled: %d, now %s\n", (int)off, current().UTF8String);
        NSDictionary *saved = [NSDictionary dictionaryWithContentsOfFile:settings];
        printf("saved: %s, enabled %s\n", [saved[@"AppleCurrentKeyboardLayoutInputSourceID"] UTF8String],
               [[saved[@"AppleEnabledInputSources"] valueForKey:@"KeyboardLayout Name"] componentsJoinedByString:@", "].UTF8String);
        kill(server, SIGTERM);
        [NSFileManager.defaultManager removeItemAtPath:home error:NULL];
        return 0;
    }
}
