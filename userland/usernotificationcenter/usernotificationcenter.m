/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-usernotificationcenter: shows CFUserNotification's alerts (macOS's
 * UserNotificationCenter), for daemons, tools and plug-ins without a user interface.
 * CoreFoundation's calls (CFUserNotification_Finch.c, where the messages are described)
 * reach this per-user agent as the Mach service com.apple.UNCUserNotification, which starts
 * it on demand. Alerts don't wait for each other. One is answered by its buttons, by its
 * timeout or by being cancelled, and goes away if the program that asked does.
 */
#import <AppKit/AppKit.h>
#include <bsm/libbsm.h>
#include <mach/mach.h>
#include <servers/bootstrap.h>

#define SERVICE "com.apple.UNCUserNotification"
enum { CancelFlag = 0x8, UpdateFlag = 0x10, LargestRequest = 1 << 20 };

typedef struct {
    mach_msg_header_t header;
    uint32_t zero;
    unsigned char body[];
} Message;
#define BODY offsetof(Message, body)

static NSMutableDictionary<NSNumber *, id> *alerts;   /* by token */

@interface FinchNotice : NSObject <NSWindowDelegate>
@property (strong) NSDictionary *info;
@property CFOptionFlags flags;
@property (strong) NSNumber *token;
@property mach_port_t replyPort;   /* a send-once right, or none for a notice */
@property (strong) dispatch_source_t gone;
@property (strong) NSAlert *alert;
@property (strong) NSTimer *timer;
@property (strong) NSBundle *strings;
@property (strong) NSArray<NSTextField *> *fields;
@property (strong) NSArray<NSButton *> *checks;
@property (strong) NSPopUpButton *popUp;
@end

@implementation FinchNotice

- (NSString *)localized:(id)text
{
    if ([text isKindOfClass:[NSArray class]]) {   /* (pieces, each a key of its own) */
        NSMutableString *all = [NSMutableString string];
        for (id piece in text) [all appendString:[self localized:piece]];
        return all;
    }
    if (![text isKindOfClass:[NSString class]]) return @"";
    return self.strings ? [self.strings localizedStringForKey:text value:text table:nil] : text;
}

/* A title or a list of them. */
- (NSArray<NSString *> *)titlesForKey:(CFStringRef)key
{
    id value = self.info[(__bridge NSString *)key];
    NSMutableArray *titles = [NSMutableArray array];
    for (id title in [value isKindOfClass:[NSArray class]] ? value : value ? @[ value ] : @[]) [titles addObject:[self localized:title]];
    return titles;
}

- (NSString *)path:(NSString *)key
{
    id path = self.info[key];
    return [path isKindOfClass:[NSString class]] ? path : nil;
}

/* Text fields, a pop-up menu, checkboxes or radio buttons and a progress bar, downwards. */
- (NSView *)accessory
{
    NSMutableArray<NSView *> *rows = [NSMutableArray array];
    NSMutableArray *fields = [NSMutableArray array], *checks = [NSMutableArray array];
    NSArray *titles = [self titlesForKey:kCFUserNotificationTextFieldTitlesKey];
    id given = self.info[(__bridge NSString *)kCFUserNotificationTextFieldValuesKey];
    NSArray *values = [given isKindOfClass:[NSArray class]] ? given : given ? @[ given ] : @[];
    const CGFloat width = 230;
    for (NSUInteger i = 0; i < titles.count; i++) {
        BOOL secure = i < 8 && (self.flags & CFUserNotificationSecureTextField((CFIndex)i));
        NSTextField *label = [NSTextField labelWithString:titles[i]];
        label.frame = NSMakeRect(0, 0, width, 17);
        NSTextField *field = [[secure ? [NSSecureTextField class] : [NSTextField class] alloc] initWithFrame:NSMakeRect(0, 0, width, 24)];
        if (i < values.count && [values[i] isKindOfClass:[NSString class]]) field.stringValue = values[i];
        [rows addObjectsFromArray:@[ label, field ]];
        [fields addObject:field];
    }
    titles = [self titlesForKey:kCFUserNotificationPopUpTitlesKey];
    if (titles.count) {
        self.popUp = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0, 0, width, 25) pullsDown:NO];
        for (NSString *title in titles) {   /* (addItemWithTitle: would drop an equal one) */
            [self.popUp.menu addItemWithTitle:title action:nil keyEquivalent:@""];
        }
        NSUInteger selected = (self.flags >> 24) & 0xff;
        id chosen = self.info[(__bridge NSString *)kCFUserNotificationPopUpSelectionKey];
        if (chosen && [titles containsObject:[self localized:chosen]]) selected = [titles indexOfObject:[self localized:chosen]];
        [self.popUp selectItemAtIndex:(NSInteger)MIN(selected, titles.count - 1)];
        [rows addObject:self.popUp];
    }
    titles = [self titlesForKey:kCFUserNotificationCheckBoxTitlesKey];
    BOOL radio = (self.flags & kCFUserNotificationUseRadioButtonsFlag) != 0;
    for (NSUInteger i = 0; i < titles.count; i++) {
        NSButton *check = radio ? [NSButton radioButtonWithTitle:titles[i] target:self action:@selector(choose:)]
                                : [NSButton checkboxWithTitle:titles[i] target:nil action:NULL];
        check.frame = NSMakeRect(0, 0, width, 18);
        check.state = i < 8 && (self.flags & CFUserNotificationCheckBoxChecked((CFIndex)i)) ? NSControlStateValueOn : NSControlStateValueOff;
        [rows addObject:check];
        [checks addObject:check];
    }
    id progress = self.info[(__bridge NSString *)kCFUserNotificationProgressIndicatorValueKey];
    if (progress) {
        NSProgressIndicator *bar = [[NSProgressIndicator alloc] initWithFrame:NSMakeRect(0, 0, width, 20)];
        bar.style = NSProgressIndicatorStyleBar;
        /* A number is how much is done, from 0 to 1; anything else is unknown. */
        bar.indeterminate = CFGetTypeID((__bridge CFTypeRef)progress) != CFNumberGetTypeID();
        if (bar.indeterminate) {
            [bar startAnimation:nil];
        } else {
            bar.maxValue = 1;
            bar.doubleValue = [progress doubleValue];
        }
        [rows addObject:bar];
    }
    self.fields = fields;
    self.checks = checks;
    if (!rows.count) return nil;
    CGFloat height = -8;
    for (NSView *row in rows) height += row.frame.size.height + 8;
    NSView *all = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, width, height)];
    CGFloat y = height;
    for (NSView *row in rows) {
        y -= row.frame.size.height;
        [row setFrameOrigin:NSMakePoint(0, y)];
        [all addSubview:row];
        y -= 8;
    }
    for (NSUInteger i = 0; i < fields.count; i++) [fields[i] setNextKeyView:fields[(i + 1) % fields.count]];
    return all;
}

- (void)choose:(NSButton *)sender
{
    for (NSButton *check in self.checks) check.state = check == sender ? NSControlStateValueOn : NSControlStateValueOff;
}

- (void)show
{
    NSString *strings = [self path:@"LocalizationPath"], *icon = [self path:@"IconPath"], *sound = [self path:@"SoundPath"];
    self.strings = strings ? [NSBundle bundleWithPath:strings] : nil;
    NSAlert *alert = [[NSAlert alloc] init];
    alert.alertStyle = (self.flags & 3) == kCFUserNotificationStopAlertLevel ? NSAlertStyleCritical
                     : (self.flags & 3) == kCFUserNotificationCautionAlertLevel ? NSAlertStyleWarning : NSAlertStyleInformational;
    alert.messageText = [self localized:self.info[(__bridge NSString *)kCFUserNotificationAlertHeaderKey]];
    alert.informativeText = [self localized:self.info[(__bridge NSString *)kCFUserNotificationAlertMessageKey]];
    NSImage *image = icon ? [[NSImage alloc] initWithContentsOfFile:icon] : nil;
    if (image) alert.icon = image;

    NSString *title = [self localized:self.info[(__bridge NSString *)kCFUserNotificationDefaultButtonTitleKey]];
    [alert addButtonWithTitle:title.length ? title : @"OK"].tag = kCFUserNotificationDefaultResponse;
    title = [self localized:self.info[(__bridge NSString *)kCFUserNotificationAlternateButtonTitleKey]];
    if (title.length) {
        NSButton *button = [alert addButtonWithTitle:title];
        button.tag = kCFUserNotificationAlternateResponse;
        button.keyEquivalent = @"\e";
    }
    title = [self localized:self.info[(__bridge NSString *)kCFUserNotificationOtherButtonTitleKey]];
    if (title.length) [alert addButtonWithTitle:title].tag = kCFUserNotificationOtherResponse;
    alert.accessoryView = [self accessory];
    [alert layout];
    /* (the alert isn't modal, so its buttons answer here) */
    for (NSButton *button in alert.buttons) {
        button.target = self;
        button.action = @selector(press:);
    }
    if (self.flags & kCFUserNotificationNoDefaultButtonFlag) {
        alert.buttons.firstObject.hidden = YES;
        alert.buttons.firstObject.keyEquivalent = @"";
    }

    NSWindow *previous = self.alert.window;
    self.alert = alert;
    NSWindow *window = alert.window;
    id top = self.info[(__bridge NSString *)kCFUserNotificationAlertTopMostKey];
    window.level = [top respondsToSelector:@selector(boolValue)] && [top boolValue] ? NSScreenSaverWindowLevel : NSModalPanelWindowLevel;
    window.hidesOnDeactivate = NO;
    if (previous) {
        [window setFrameTopLeftPoint:NSMakePoint(NSMinX(previous.frame), NSMaxY(previous.frame))];
        [previous orderOut:nil];
    } else {
        [window center];
        [NSApp activateIgnoringOtherApps:YES];
        if (sound) [[[NSSound alloc] initWithContentsOfFile:sound byReference:YES] play];
    }
    [window makeKeyAndOrderFront:nil];
    if (self.fields.count) [window makeFirstResponder:self.fields[0]];

    [self.timer invalidate];
    self.timer = nil;
    double timeout = [self.info[@"Timeout"] respondsToSelector:@selector(doubleValue)] ? [self.info[@"Timeout"] doubleValue] : 0;
    if (timeout > 0) {
        self.timer = [NSTimer timerWithTimeInterval:timeout target:self selector:@selector(expire:) userInfo:nil repeats:NO];
        [[NSRunLoop mainRunLoop] addTimer:self.timer forMode:NSRunLoopCommonModes];
    }
}

- (void)press:(NSButton *)sender { [self finish:(CFOptionFlags)sender.tag]; }
- (void)expire:(NSTimer *)timer { [self finish:kCFUserNotificationCancelResponse]; }

- (void)close
{
    [self.timer invalidate];
    self.timer = nil;
    [self.alert.window orderOut:nil];
    [alerts removeObjectForKey:self.token];
}

- (void)finish:(CFOptionFlags)answer
{
    __attribute__((objc_precise_lifetime, unused)) FinchNotice *kept = self;   /* (-close lets go of it) */
    for (NSUInteger i = 0; i < MIN(self.checks.count, 8u); i++)
        if (self.checks[i].state == NSControlStateValueOn) answer |= CFUserNotificationCheckBoxChecked((CFIndex)i);
    if (self.popUp) answer |= CFUserNotificationPopUpSelection(self.popUp.indexOfSelectedItem);
    NSMutableDictionary *response = [NSMutableDictionary dictionary];
    if (self.fields.count) response[(__bridge NSString *)kCFUserNotificationTextFieldValuesKey] = [self.fields valueForKey:@"stringValue"];
    [self close];
    mach_port_t port = self.replyPort;
    self.replyPort = MACH_PORT_NULL;
    if (!port) return;
    NSData *body = [NSPropertyListSerialization dataWithPropertyList:response format:NSPropertyListXMLFormat_v1_0 options:0 error:NULL];
    mach_msg_size_t size = (mach_msg_size_t)(BODY + ((body.length + 3) & ~3u));
    /* The right is given away once nothing watches it. */
    dispatch_source_set_cancel_handler(self.gone, ^{
        Message *m = calloc(1, size);
        m->header.msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_MOVE_SEND_ONCE, 0);
        m->header.msgh_size = size;
        m->header.msgh_remote_port = port;
        m->header.msgh_id = (mach_msg_id_t)answer;
        memcpy(m->body, body.bytes, body.length);
        if (mach_msg(&m->header, MACH_SEND_MSG | MACH_SEND_TIMEOUT, size, 0, MACH_PORT_NULL, 100, MACH_PORT_NULL)) mach_msg_destroy(&m->header);
        free(m);
    });
    dispatch_source_cancel(self.gone);
}

/* Take the alert away with the program that asked for it. */
- (void)watch
{
    if (!self.replyPort) return;
    mach_port_t port = self.replyPort;
    self.gone = dispatch_source_create(DISPATCH_SOURCE_TYPE_MACH_SEND, port, DISPATCH_MACH_SEND_DEAD, dispatch_get_main_queue());
    __weak FinchNotice *weak = self;
    dispatch_source_set_event_handler(self.gone, ^{
        FinchNotice *notice = weak;
        if (!notice.replyPort) return;
        notice.replyPort = MACH_PORT_NULL;
        [notice close];
        dispatch_source_set_cancel_handler(notice.gone, ^{ mach_port_deallocate(mach_task_self(), port); });
        dispatch_source_cancel(notice.gone);
    });
    dispatch_resume(self.gone);
}
@end

/* One message from a program: `flags` and `info` are its id and property list. Takes `reply`. */
static void
request(CFOptionFlags flags, NSDictionary *info, mach_port_t reply)
{
    NSNumber *token = info[@"Token"];
    BOOL whole = [token isKindOfClass:[NSNumber class]];
    FinchNotice *notice = whole ? alerts[token] : nil;
    if (whole && !(flags & (CancelFlag | UpdateFlag)) && !notice) {
        notice = [[FinchNotice alloc] init];
        notice.token = token;
        notice.info = info;
        notice.flags = flags;
        notice.replyPort = reply;
        alerts[token] = notice;
        [notice watch];
        [notice show];
        return;
    }
    if (notice && flags & CancelFlag) {
        [notice finish:kCFUserNotificationCancelResponse];
    } else if (notice && flags & UpdateFlag) {
        notice.info = info;
        notice.flags = flags;
        [notice show];
    }
    if (reply) mach_port_deallocate(mach_task_self(), reply);
}

static void
receive(mach_port_t service)
{
    mach_msg_size_t size = LargestRequest + MAX_TRAILER_SIZE;
    Message *m = malloc(size);
    if (!m) return;
    kern_return_t r = mach_msg(&m->header, MACH_RCV_MSG | MACH_RCV_TIMEOUT | MACH_RCV_TRAILER_TYPE(MACH_MSG_TRAILER_FORMAT_0) |
        MACH_RCV_TRAILER_ELEMENTS(MACH_RCV_TRAILER_AUDIT), 0, size, service, 0, MACH_PORT_NULL);
    if (r) {
        free(m);
        return;
    }
    if (m->header.msgh_bits & MACH_MSGH_BITS_COMPLEX || m->header.msgh_size <= BODY) {
        mach_msg_destroy(&m->header);
        free(m);
        return;
    }
    mach_msg_audit_trailer_t *trailer = (void *)((char *)m + round_msg(m->header.msgh_size));
    pid_t pid = audit_token_to_pid(trailer->msgh_audit);
    NSData *data = [NSData dataWithBytes:m->body length:m->header.msgh_size - BODY];
    id info = [NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:NULL];
    mach_port_t reply = m->header.msgh_remote_port;
    id token = [info isKindOfClass:[NSDictionary class]] ? info[@"Token"] : nil;
    /* This opens the files a request names, so one from another user (to root's instance) has none. */
    uid_t uid = audit_token_to_euid(trailer->msgh_audit);
    if (token && uid != 0 && uid != geteuid()) {
        NSMutableDictionary *plain = [info mutableCopy];
        [plain removeObjectsForKeys:@[ @"IconPath", @"SoundPath", @"LocalizationPath" ]];
        info = plain;
    }
    /* A program can change only its own alerts. */
    if ([token isKindOfClass:[NSNumber class]] && ([token unsignedIntValue] >> 16) == ((uint32_t)pid & 0xffff))
        request((CFOptionFlags)(uint32_t)m->header.msgh_id, info, reply);
    else if (reply)
        mach_port_deallocate(mach_task_self(), reply);
    free(m);
}

#ifndef FINCH_TEST
int
main(void)
{
    @autoreleasepool {
        alerts = [NSMutableDictionary dictionary];
        mach_port_t service = MACH_PORT_NULL;
        kern_return_t r = bootstrap_check_in(bootstrap_port, SERVICE, &service);
        if (r) {
            fprintf(stderr, "finch-usernotificationcenter: %s: %s\n", SERVICE, bootstrap_strerror(r));
            return 1;
        }
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        dispatch_source_t source = dispatch_source_create(DISPATCH_SOURCE_TYPE_MACH_RECV, service, 0, dispatch_get_main_queue());
        dispatch_source_set_event_handler(source, ^{ receive(service); });
        dispatch_resume(source);
        [NSApp finishLaunching];
        [NSApp run];
    }
    return 0;
}
#endif
