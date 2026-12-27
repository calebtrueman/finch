/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-appkit-notices-window-test: CFUserNotification from the call to the answer: the
 * agent's code (userland/usernotificationcenter) shows the alerts in this process, on a
 * headless Finch window server, and clicks and keys sent through the server answer them.
 * Buttons, text fields (one secure), a pop-up, checkboxes and radio buttons, an update, a
 * cancel, a timeout, a notice, two alerts at once, localized text, and a program that goes
 * away. Finch-only: compare with appkit-notices-window-test.expected.
 *
 *   finch-appkit-notices-window-test [path to finch-windowserver]
 */
#define FINCH_TEST 1
#include "../usernotificationcenter/usernotificationcenter.m"
#include "../WindowServer/FinchWSProtocol.h"
#include "usernotification-stand-in.h"
#include <signal.h>
#include <spawn.h>
#include <sys/wait.h>

extern char **environ;
bool FWSConnect(void);
void FWSPostEvent(const FWSEvent *e);
CGImageRef FWSCopyScreenImage(void);

static const double kScreenHeight = 600;

static void
post(uint32_t type, NSPoint p, unichar c, uint32_t code)
{
    FWSEvent e;
    memset(&e, 0, sizeof e);
    e.type = type;
    e.screen_x = p.x, e.screen_y = kScreenHeight - p.y;
    e.key_code = code;
    if (c) {
        e.characters[0] = e.unmodified[0] = c;
        e.length = 1;
    }
    FWSPostEvent(&e);
}

static void
pump(double seconds)
{
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:seconds];
    for (NSEvent *e; (e = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:until inMode:NSDefaultRunLoopMode dequeue:YES]);) [NSApp sendEvent:e];
}

static void
until(BOOL (^done)(void))
{
    for (int i = 0; i < 200 && !done(); i++) pump(0.05);
    pump(0.1);
}

static void
click(NSView *v)
{
    NSRect r = [v.window convertRectToScreen:[v convertRect:v.bounds toView:nil]];
    NSPoint p = NSMakePoint([v isKindOfClass:[NSButton class]] ? NSMinX(r) + MIN(r.size.width / 2, 20) : NSMidX(r), NSMidY(r));
    post(FWS_EVENT_LEFT_DOWN, p, 0, 0);
    post(FWS_EVENT_LEFT_UP, p, 0, 0);
    pump(0.2);
}

static void
type(NSString *s)
{
    for (NSUInteger i = 0; i < s.length; i++) {
        unichar c = [s characterAtIndex:i];
        uint32_t code = c == '\r' ? 36 : c == '\e' ? 53 : c == '\t' ? 48 : 0;
        post(FWS_EVENT_KEY_DOWN, NSZeroPoint, c, code);
        post(FWS_EVENT_KEY_UP, NSZeroPoint, c, code);
    }
    pump(0.2);
}

static CFUserNotificationRef
ask(double timeout, CFOptionFlags flags, NSDictionary *d)
{
    SInt32 error = 0;
    NSUInteger before = alerts.count;
    CFUserNotificationRef n = CFUserNotificationCreate(NULL, timeout, flags, &error, (__bridge CFDictionaryRef)d);
    if (!n) printf("not created: %d\n", error);
    until(^{ return (BOOL)(alerts.count > before); });
    return n;
}

static FinchNotice *
shown(void)
{
    return alerts[[alerts.allKeys sortedArrayUsingSelector:@selector(compare:)].lastObject];
}

/* FINCH_ANWT_PNG=prefix writes the screen as prefixN.png, to look at. */
static void
describe(FinchNotice *notice)
{
    static int shots;
    const char *prefix = getenv("FINCH_ANWT_PNG");
    if (prefix) {
        CGImageRef screen = FWSCopyScreenImage();
        NSData *png = [[[NSBitmapImageRep alloc] initWithCGImage:screen] representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        [png writeToFile:[NSString stringWithFormat:@"%s%d.png", prefix, shots++] atomically:NO];
        CGImageRelease(screen);
    }
    NSAlert *a = notice.alert;
    printf("  %s | %s | visible %d key %d style %lu |", a.messageText.UTF8String, a.informativeText.UTF8String, a.window.isVisible, a.window.isKeyWindow, a.alertStyle);
    for (NSButton *b in a.buttons) printf(" [%s]%s", b.title.UTF8String, b.isHidden ? " hidden" : "");
    for (NSView *v in a.accessoryView.subviews) printf(" %s", NSStringFromClass([v class]).UTF8String);
    printf("\n");
}

static void
answer_of(const char *what, CFUserNotificationRef n)
{
    CFOptionFlags flags = 99;
    pump(0.1);
    SInt32 r = CFUserNotificationReceiveResponse(n, 1, &flags);
    printf("%s: %x flags %lx", what, r, flags);
    for (CFIndex i = 0; i < 3; i++) {
        NSString *s = (__bridge id)CFUserNotificationGetResponseValue(n, kCFUserNotificationTextFieldValuesKey, i);
        if (s) printf(" '%s'", s.UTF8String);
    }
    printf(" | %lu left\n", alerts.count);
    CFRelease(n);
}

static void
tests(void)
{
    NSDictionary *three = @{ @"AlertHeader" : @"Header", @"AlertMessage" : @"Message", @"DefaultButtonTitle" : @"Yes", @"AlternateButtonTitle" : @"No", @"OtherButtonTitle" : @"Perhaps" };
    for (NSUInteger i = 0; i < 3; i++) {
        CFUserNotificationRef n = ask(0, i, three);
        describe(shown());
        click(shown().alert.buttons[i]);
        answer_of("button", n);
    }
    CFUserNotificationRef n = ask(0, 3, three);
    type(@"\r");
    answer_of("Return", n);
    n = ask(0, 3, three);
    type(@"\e");
    answer_of("Escape", n);
    n = ask(0, 0, @{});
    describe(shown());
    type(@"\r");
    answer_of("nothing given", n);

    n = ask(0, CFUserNotificationSecureTextField(1) | CFUserNotificationCheckBoxChecked(1) | CFUserNotificationPopUpSelection(2),
        @{ @"AlertHeader" : @"Fields", @"TextFieldTitles" : @[ @"Name", @"Password" ], @"TextFieldValues" : @[ @"", @"x" ], @"PopUpTitles" : @[ @"a", @"b", @"b" ], @"CheckBoxTitles" : @[ @"one", @"two", @"three" ] });
    describe(shown());
    type(@"me");
    click(shown().fields[1]);
    type(@"secret");
    click(shown().checks[0]);
    click(shown().checks[1]);
    printf("  values %s, %s\n", shown().fields[0].stringValue.UTF8String, shown().fields[1].stringValue.UTF8String);
    [shown().popUp selectItemAtIndex:1];
    click(shown().alert.buttons[0]);
    answer_of("fields", n);

    n = ask(0, kCFUserNotificationUseRadioButtonsFlag | CFUserNotificationCheckBoxChecked(0), @{ @"AlertHeader" : @"Radio", @"CheckBoxTitles" : @[ @"one", @"two", @"three" ], @"TextFieldTitles" : @"Alone" });
    click(shown().checks[2]);
    click(shown().alert.buttons[0]);
    answer_of("radio", n);

    n = ask(0, kCFUserNotificationNoDefaultButtonFlag, @{ @"AlertHeader" : @"Working", @"ProgressIndicatorValue" : @0.25 });
    describe(shown());
    NSWindow *first = shown().alert.window;
    type(@"\r");
    printf("  still there after Return %d\n", first.isVisible);
    CFUserNotificationUpdate(n, 0, 0, (__bridge CFDictionaryRef) @{ @"AlertHeader" : @"Done", @"DefaultButtonTitle" : @"Fine" });
    pump(0.3);
    describe(shown());
    printf("  the first is gone %d\n", !first.isVisible);
    CFUserNotificationCancel(n);
    pump(0.3);
    answer_of("cancelled", n);

    n = ask(1, 0, three);
    until(^{ return (BOOL)!alerts.count; });
    answer_of("timed out", n);

    CFUserNotificationDisplayNotice(1, kCFUserNotificationNoteAlertLevel, NULL, NULL, NULL, CFSTR("Notice"), NULL, NULL);
    until(^{ return (BOOL)(alerts.count > 0); });
    describe(shown());
    until(^{ return (BOOL)!alerts.count; });
    printf("notice gone: %lu left\n", alerts.count);

    n = ask(0, 0, three);
    CFUserNotificationRef second = ask(0, 0, @{ @"AlertHeader" : @"Second" });
    printf("two: %lu\n", alerts.count);
    type(@"\r");
    answer_of("second", second);
    CFRelease(n);   /* (its port dies, as the program's would) */
    until(^{ return (BOOL)!alerts.count; });
    printf("abandoned: %lu left\n", alerts.count);

    NSString *bundle = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"finch-notices-%d.bundle", getpid()]];
    NSString *strings = [bundle stringByAppendingPathComponent:@"Contents/Resources/en.lproj"];
    [[NSFileManager defaultManager] createDirectoryAtPath:strings withIntermediateDirectories:YES attributes:nil error:NULL];
    [@{ @"HEAD" : @"A header", @"OK_KEY" : @"Go", @"A" : @"Two ", @"B" : @"pieces" } writeToFile:[strings stringByAppendingPathComponent:@"Localizable.strings"] atomically:NO];
    n = ask(0, 0, @{ @"AlertHeader" : @"HEAD", @"AlertMessage" : @[ @"A", @"B" ], @"DefaultButtonTitle" : @"OK_KEY", @"AlternateButtonTitle" : @"Untranslated",
        @"LocalizationURL" : [NSURL fileURLWithPath:bundle] });
    describe(shown());
    type(@"\r");
    answer_of("localized", n);
    [[NSFileManager defaultManager] removeItemAtPath:bundle error:NULL];
}

int
main(int argc, char **argv)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        const char *server = argc > 1 ? argv[1] : "/usr/libexec/finch-windowserver";
        char sock[64];
        snprintf(sock, sizeof sock, "/tmp/finch-anwt.%d", getpid());
        setenv(FWS_SOCKET_ENV, sock, 1);
        if (!stand_in()) {
            printf("CoreFoundation's lookups don't reach the stand-in\n");
            return 1;
        }
        pid_t pid;
        char *args[] = { (char *)server, "--headless", "--size", "800x600", "--scale", "2", NULL };
        if (posix_spawn(&pid, server, NULL, NULL, args, environ)) {
            printf("can't start %s\n", server);
            return 1;
        }
        for (int i = 0; i < 100 && !FWSConnect(); i++) usleep(20000);
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        [NSApp finishLaunching];
        alerts = [NSMutableDictionary dictionary];
        mach_port_t service = stand_in_service;
        dispatch_source_t source = dispatch_source_create(DISPATCH_SOURCE_TYPE_MACH_RECV, service, 0, dispatch_get_main_queue());
        dispatch_source_set_event_handler(source, ^{ receive(service); });
        dispatch_resume(source);
        tests();
        kill(pid, SIGTERM);
        waitpid(pid, NULL, 0);
        unlink(sock);
    }
    return 0;
}
