/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The login window's screen (docs/design/FIELDWORK.md, "Logging in"): over the desktop, the
 * strip along the top with the Finch mark, the computer's name and the time, and one sheet
 * of slate in the middle. The sheet has the people who can log in and a password field, or, on
 * a system with no account yet, the form for the first. Restart and Shut Down are at its foot.
 *
 * Everything can be done from the keyboard, and what has it always shows. A refusal says what was
 * refused in words, in the same place. The lock of a session is the same screen for its one user.
 */
#import "LoginWindow.h"
#import "SecretField.h"
#import <Carbon/Carbon.h>
#include "../../account-tools/account_tools.h"

void FWSSetNight(bool on); /* (userland/CoreGraphics) */
void FWSSetKeyLayout(const char *identifier);
CGError CGSSetSecureEventInput(int connection, bool enabled);

enum { kStrip = 24, kSheet = 380, kPad = 28, kPerson = 44, kSeen = 6 };

static NSFont *
technical(CGFloat size, NSFontWeight weight)
{
    return [NSFont monospacedSystemFontOfSize:size weight:weight];
}

static BOOL
is_night(void)
{
    return [[NSAppearance currentDrawingAppearance].name rangeOfString:@"Dark"].location != NSNotFound;
}

static void
fill(NSRect r)
{
    NSRectFillUsingOperation(r, NSCompositingOperationSourceOver);
}

#pragma mark - The people

@interface PeopleView : NSView
@property (nonatomic, copy) NSArray<NSDictionary *> *people; /* name, full; no name: someone who isn't listed */
@property (nonatomic) NSInteger chosen;
@property (nonatomic) BOOL enabled;
@property (nonatomic, copy) void (^onChoose)(void);
@end

@implementation PeopleView

- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return _enabled && _people.count > 1; }
- (BOOL)canBecomeKeyView { return [self acceptsFirstResponder]; }
- (BOOL)becomeFirstResponder { [self setNeedsDisplay:YES]; return YES; }
- (BOOL)resignFirstResponder { [self setNeedsDisplay:YES]; return YES; }
- (NSRect)rectOfRow:(NSInteger)i { return NSMakeRect(0, i * kPerson, NSWidth([self bounds]), kPerson); }

- (void)setChosen:(NSInteger)i
{
    i = MAX(0, MIN((NSInteger)_people.count - 1, i));
    if (i == _chosen)
        return;
    _chosen = i;
    [self scrollRectToVisible:[self rectOfRow:i]];
    [self setNeedsDisplay:YES];
    if (_onChoose)
        _onChoose();
}

- (void)drawRect:(NSRect)dirty
{
    BOOL focused = [[self window] firstResponder] == self;
    for (NSInteger i = 0; i < (NSInteger)_people.count; i++) {
        NSRect r = [self rectOfRow:i];
        if (!NSIntersectsRect(r, dirty))
            continue;
        if (i == _chosen) {
            [[NSColor selectedTextBackgroundColor] setFill];
            fill(r);
            [[NSColor controlAccentColor] setFill];
            fill(NSMakeRect(0, NSMinY(r), 3, kPerson));
            if (focused) {
                [[NSColor controlAccentColor] setStroke];
                NSBezierPath *ring = [NSBezierPath bezierPathWithRect:NSInsetRect(r, 1, 1)];
                ring.lineWidth = 2;
                [ring stroke];
            }
        }
        NSString *full = _people[i][@"full"], *name = _people[i][@"name"];
        NSMutableParagraphStyle *cut = [NSMutableParagraphStyle new];
        cut.lineBreakMode = NSLineBreakByTruncatingTail;
        [full drawInRect:NSMakeRect(14, NSMinY(r) + (name ? 5 : 13), NSWidth(r) - 28, 18)
            withAttributes:@{NSFontAttributeName : [NSFont systemFontOfSize:13 weight:NSFontWeightMedium], NSParagraphStyleAttributeName : cut,
                             NSForegroundColorAttributeName : [NSColor labelColor]}];
        [name drawInRect:NSMakeRect(14, NSMinY(r) + 24, NSWidth(r) - 28, 14)
            withAttributes:@{NSFontAttributeName : technical(10.5, NSFontWeightRegular), NSParagraphStyleAttributeName : cut,
                             NSForegroundColorAttributeName : i == _chosen ? [NSColor labelColor] : [NSColor secondaryLabelColor]}];
    }
}

- (void)mouseDown:(NSEvent *)event
{
    NSInteger i = (NSInteger)floor([self convertPoint:[event locationInWindow] fromView:nil].y / kPerson);
    if (!_enabled || i < 0 || i >= (NSInteger)_people.count)
        return;
    [self setChosen:i];
    if (_onChoose)
        _onChoose();
}

- (void)keyDown:(NSEvent *)event
{
    unichar key = [[event charactersIgnoringModifiers] length] ? [[event charactersIgnoringModifiers] characterAtIndex:0] : 0;
    if (key == NSUpArrowFunctionKey || key == NSDownArrowFunctionKey)
        [self setChosen:_chosen + (key == NSUpArrowFunctionKey ? -1 : 1)];
    else if (key == '\r' || key == '\t')
        [[self window] selectNextKeyView:self];
    else if (key == 0x19)
        [[self window] selectPreviousKeyView:self];
    else
        [super keyDown:event];
}

- (BOOL)isAccessibilityElement { return YES; }
- (NSAccessibilityRole)accessibilityRole { return NSAccessibilityListRole; }
- (NSString *)accessibilityLabel { return @"People"; }
- (id)accessibilityValue { return _chosen < (NSInteger)_people.count ? _people[_chosen][@"full"] : nil; }

@end

/* A button is a stop for Tab here whatever the keyboard settings say: there may be no pointer. */
@interface StopButton : NSButton
@end
@implementation StopButton
- (BOOL)canBecomeKeyView { return [self isEnabled] && ![self isHiddenOrHasHiddenAncestor]; }
- (BOOL)acceptsFirstResponder { return [self isEnabled]; }
@end

/* The keyboard's layout, in the strip: a password is typed blind, so what it's typed with is said. */
@interface KeyboardButton : NSPopUpButton
@end
@implementation KeyboardButton
- (BOOL)canBecomeKeyView { return [self isEnabled]; }
- (BOOL)acceptsFirstResponder { return [self isEnabled]; }
- (void)drawRect:(NSRect)dirty
{
    NSRect b = [self bounds];
    BOOL focused = [[self window] firstResponder] == self;
    NSColor *ink = [self isEnabled] ? [NSColor labelColor] : [NSColor disabledControlTextColor];
    NSDictionary *a = @{NSFontAttributeName : technical(11, NSFontWeightMedium), NSForegroundColorAttributeName : ink};
    NSString *title = [self titleOfSelectedItem].uppercaseString;
    NSSize t = [title sizeWithAttributes:a];
    CGFloat x = NSMaxX(b) - 14, y = floor(NSMidY(b));
    [title drawAtPoint:NSMakePoint(x - 8 - ceil(t.width), floor((NSHeight(b) - t.height) / 2)) withAttributes:a];
    NSBezierPath *arrow = [NSBezierPath bezierPath];
    CGFloat down = [self isFlipped] ? 1 : -1;
    [arrow moveToPoint:NSMakePoint(x, y - 1.5 * down)];
    [arrow lineToPoint:NSMakePoint(x + 3.5, y + 2 * down)];
    [arrow lineToPoint:NSMakePoint(x + 7, y - 1.5 * down)];
    [ink setStroke];
    [arrow stroke];
    if (focused) {
        NSBezierPath *ring = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b, 1, 1) xRadius:2 yRadius:2];
        ring.lineWidth = 2;
        [[NSColor controlAccentColor] setStroke];
        [ring stroke];
    }
}
@end

#pragma mark - The sheet and the strip

@interface SheetView : NSView
@end
@implementation SheetView
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty
{
    NSRect b = [self bounds];
    NSBezierPath *shape = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b, 0.5, 0.5) xRadius:6 yRadius:6];
    [[NSColor controlBackgroundColor] setFill];
    [shape fill];
    [[NSColor tertiaryLabelColor] setStroke];
    [shape stroke];
}
@end

@interface StripView : NSView
@property (nonatomic, copy) NSString *time, *computer;
@end
@implementation StripView {
    NSImage *_mark, *_markNight;
}
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty
{
    NSRect b = [self bounds];
    [[NSColor controlBackgroundColor] setFill];
    fill(b);
    [[NSColor separatorColor] setFill];
    fill(NSMakeRect(0, NSMaxY(b) - 1, NSWidth(b), 1));
    if (!_mark) {
        _mark = [NSImage imageNamed:@"wordmark"];
        _markNight = [NSImage imageNamed:@"wordmark-dark"];
    }
    NSImage *m = is_night() ? _markNight : _mark;
    NSSize s = m.size;
    [m drawInRect:NSMakeRect(10, floor((kStrip - s.height) / 2), s.width, s.height) fromRect:NSZeroRect
        operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
    NSDictionary *a = @{NSFontAttributeName : technical(11, NSFontWeightMedium), NSForegroundColorAttributeName : [NSColor labelColor]};
    NSSize t = [_time sizeWithAttributes:a];
    [_time drawAtPoint:NSMakePoint(NSMaxX(b) - 14 - ceil(t.width), floor((kStrip - t.height) / 2)) withAttributes:a];
}
- (NSAccessibilityRole)accessibilityRole { return NSAccessibilityStaticTextRole; }
- (BOOL)isAccessibilityElement { return YES; }
- (id)accessibilityValue { return _time; }
@end

/* What is typed while a password is checked waits for the answer. */
@interface ScreenWindow : NSWindow
@property (copy) BOOL (^held)(NSEvent *event);
@end
@implementation ScreenWindow
- (void)sendEvent:(NSEvent *)event
{
    if (event.type != NSEventTypeKeyDown || !_held(event))
        [super sendEvent:event];
}
- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)canBecomeMainWindow { return YES; }
@end

#pragma mark - The screen

@interface LoginScreen : NSObject <NSTextFieldDelegate>
- (instancetype)initWithSystem:(const struct login_system *)system;
- (void)show;
- (void)say:(NSString *)text;
@end

@implementation LoginScreen {
    const struct login_system *_system;
    ScreenWindow *_window;
    StripView *_strip;
    SheetView *_sheet;
    NSArray<NSDictionary *> *_people;
    PeopleView *_list;
    SecretField *_password, *_again;
    NSTextField *_who; /* the account's name, for someone who isn't listed */
    NSTextField *_full, *_account, *_computer, *_message;
    NSMutableDictionary<NSString *, NSNumber *> *_looks;
    dispatch_queue_t _looking;
    NSButton *_go, *_restart, *_shutDown;
    KeyboardButton *_keyboard;
    NSDateFormatter *_clock;
    NSTimer *_tick;
    dispatch_queue_t _work; /* checks and the first account, one at a time */
    NSMutableArray<NSEvent *> *_held;
    BOOL _busy, _accountTyped, _computerTyped, _capsLock;
    NSString *_said;
}

- (instancetype)initWithSystem:(const struct login_system *)system
{
    if ((self = [super init])) {
        _system = system;
        _work = dispatch_queue_create("org.finch.loginwindow.work", DISPATCH_QUEUE_SERIAL);
        _looking = dispatch_queue_create("org.finch.loginwindow.look", DISPATCH_QUEUE_SERIAL);
        _looks = [NSMutableDictionary dictionary];
        _held = [NSMutableArray array];
    }
    return self;
}

- (void)show
{
    NSRect screen = [[NSScreen mainScreen] frame];
    _window = [[ScreenWindow alloc] initWithContentRect:screen styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    __weak LoginScreen *me = self;
    _window.held = ^(NSEvent *event) { return [me hold:event]; };
    _window.title = _system->unlocking ? @"Lock" : @"Login Window";
    _window.releasedWhenClosed = NO;
    _window.opaque = NO;
    _window.backgroundColor = [NSColor clearColor];
    _window.hasShadow = NO;
    _window.level = NSScreenSaverWindowLevel;
    _window.autorecalculatesKeyViewLoop = NO;
    _strip = [[StripView alloc] initWithFrame:NSMakeRect(0, NSHeight(screen) - kStrip, NSWidth(screen), kStrip)];
    [_window.contentView addSubview:_strip];
    _keyboard = [[KeyboardButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    _keyboard.accessibilityLabel = @"Keyboard";
    _keyboard.target = self;
    _keyboard.action = @selector(chooseKeyboard:);
    [_strip addSubview:_keyboard];
    [self listKeyboards];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(listKeyboards)
                                                 name:NSTextInputContextKeyboardSelectionDidChangeNotification object:nil];
    _clock = [NSDateFormatter new];
    _clock.locale = [NSLocale autoupdatingCurrentLocale];
    _clock.dateFormat = [@"EEE d MMM  " stringByAppendingString:[NSDateFormatter dateFormatFromTemplate:@"jmm" options:0 locale:_clock.locale] ?: @"HH:mm"];
    [self tick];
    [self build];
    [self look:1];
    [_window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
}

- (void)listKeyboards
{
    NSArray *sources = CFBridgingRelease(TISCreateInputSourceList(NULL, true));
    [_keyboard removeAllItems];
    for (id source in sources) {
        TISInputSourceRef s = (__bridge TISInputSourceRef)source;
        [_keyboard addItemWithTitle:(__bridge NSString *)TISGetInputSourceProperty(s, kTISPropertyLocalizedName)];
        NSMenuItem *i = _keyboard.lastItem;
        i.representedObject = (__bridge NSString *)TISGetInputSourceProperty(s, kTISPropertyInputSourceID);
        if (CFBooleanGetValue(TISGetInputSourceProperty(s, kTISPropertyInputSourceIsSelected)))
            [_keyboard selectItem:i];
    }
    [self placeKeyboard];
}

/* Left of the time, as wide as its name. */
- (void)placeKeyboard
{
    NSDictionary *a = @{NSFontAttributeName : technical(11, NSFontWeightMedium)};
    CGFloat time = ceil([_strip.time sizeWithAttributes:a].width), w = ceil([_keyboard.titleOfSelectedItem.uppercaseString sizeWithAttributes:a].width) + 32;
    _keyboard.frame = NSMakeRect(NSWidth(_strip.bounds) - 14 - time - 12 - w, 1, w, kStrip - 3);
    [_strip setNeedsDisplay:YES];
}

- (void)chooseKeyboard:(id)sender
{
    const char *identifier = [_keyboard.selectedItem.representedObject UTF8String];
    FWSSetKeyLayout(identifier);
    if (_system->keep_layout)
        _system->keep_layout(identifier);
    [self placeKeyboard];
}

- (void)tick
{
    NSDate *now = [NSDate date];
    _strip.time = [_clock stringFromDate:now].uppercaseString;
    [self placeKeyboard];
    [_tick invalidate];
    _tick = [NSTimer timerWithTimeInterval:60 - fmod(now.timeIntervalSinceReferenceDate, 60) + 0.02 target:self selector:@selector(tick)
                                  userInfo:nil repeats:NO];
    [[NSRunLoop currentRunLoop] addTimer:_tick forMode:NSRunLoopCommonModes];
}

- (NSTextField *)label:(NSString *)text font:(NSFont *)font colour:(NSColor *)colour y:(CGFloat)y height:(CGFloat)h
{
    NSTextField *t = [NSTextField labelWithString:text];
    t.font = font;
    t.textColor = colour;
    t.lineBreakMode = NSLineBreakByTruncatingTail;
    t.frame = NSMakeRect(kPad - 2, y, kSheet - 2 * kPad + 4, h);
    [_sheet addSubview:t];
    return t;
}

- (NSTextField *)field:(NSString *)label y:(CGFloat)y
{
    [self label:label font:[NSFont systemFontOfSize:12] colour:[NSColor labelColor] y:y height:16];
    NSTextField *f = [[NSTextField alloc] initWithFrame:NSMakeRect(kPad, y + 18, kSheet - 2 * kPad, 26)];
    f.font = [NSFont systemFontOfSize:13];
    f.delegate = self;
    f.accessibilityLabel = label;
    [_sheet addSubview:f];
    return f;
}

- (SecretField *)secret:(NSString *)label y:(CGFloat)y labelled:(BOOL)labelled
{
    if (labelled)
        [self label:label font:[NSFont systemFontOfSize:12] colour:[NSColor labelColor] y:y height:16];
    SecretField *f = [[SecretField alloc] initWithFrame:NSMakeRect(kPad, labelled ? y + 18 : y, kSheet - 2 * kPad, 26)];
    f.label = label;
    f.placeholder = labelled ? nil : label;
    __weak LoginScreen *me = self;
    f.entered = ^{ [me go:nil]; };
    f.changed = ^{ [me say:nil]; };
    f.capsLockChanged = ^(BOOL on) { [me capsLock:on]; };
    [_sheet addSubview:f];
    return f;
}

- (NSButton *)button:(NSString *)title action:(SEL)action
{
    StopButton *b = [StopButton new];
    b.title = title;
    b.bezelStyle = NSBezelStylePush;
    b.target = self;
    b.action = action;
    [b sizeToFit];
    [_sheet addSubview:b];
    return b;
}

/* The sheet, for the people there are: the list and a password, or the first account's form. */
- (void)build
{
    struct login_person all[64];
    size_t n = _system->people(all, sizeof all / sizeof *all);
    NSMutableArray *people = [NSMutableArray array];
    for (size_t i = 0; i < n; i++) {
        NSString *name = @(all[i].name) ?: @"?", *full = @(all[i].full);
        [people addObject:@{@"name" : name, @"full" : full.length ? full : name}];
    }
    if (n && !_system->unlocking)
        [people addObject:@{@"full" : @"Other User…"}];
    _people = people;
    [_password clear];
    [_again clear];
    [_sheet removeFromSuperview];
    _sheet = [[SheetView alloc] initWithFrame:NSMakeRect(0, 0, kSheet, 100)];
    _list = nil, _again = nil, _who = nil, _full = nil, _account = nil, _computer = nil;

    char computer[256] = "";
    _system->computer(computer, sizeof computer);
    CGFloat y = 22;
    NSFont *title = [NSFont systemFontOfSize:17 weight:NSFontWeightSemibold];
    if (n) {
        [self label:@(computer) ?: @"Finch" font:title colour:[NSColor labelColor] y:y height:22];
        y += 36;
        CGFloat h = MIN(people.count, (size_t)kSeen) * kPerson;
        NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(kPad, y, kSheet - 2 * kPad, h)];
        scroll.drawsBackground = NO;
        scroll.hasVerticalScroller = people.count > kSeen;
        _list = [[PeopleView alloc] initWithFrame:NSMakeRect(0, 0, kSheet - 2 * kPad, people.count * kPerson)];
        _list.people = people;
        _list.enabled = YES;
        __weak LoginScreen *me = self;
        _list.onChoose = ^{ [me choseSomeone]; };
        scroll.documentView = _list;
        [_sheet addSubview:scroll];
        y += h + 14;
        _who = [[NSTextField alloc] initWithFrame:NSMakeRect(kPad, y, kSheet - 2 * kPad, 26)];
        _who.font = [NSFont systemFontOfSize:13];
        _who.placeholderString = _who.accessibilityLabel = @"Account name";
        _who.delegate = self;
        _who.hidden = YES;
        [_sheet addSubview:_who];
        _password = [self secret:@"Password" y:y labelled:NO];
        _password.moved = ^(NSInteger by) { [me move:by]; };
        y += 26;
    } else {
        [self label:@"Welcome to Finch" font:title colour:[NSColor labelColor] y:y height:22];
        y += 28;
        NSTextField *why = [NSTextField wrappingLabelWithString:
            @"This computer has no accounts yet. The first one is an administrator: it can change system settings and make more accounts."];
        why.font = [NSFont systemFontOfSize:12];
        why.textColor = [NSColor secondaryLabelColor];
        why.frame = NSMakeRect(kPad - 2, y, kSheet - 2 * kPad + 4, 48);
        [_sheet addSubview:why];
        y += 58;
        _full = [self field:@"Full name" y:y], y += 54;
        _account = [self field:@"Account name" y:y], y += 54;
        _password = [self secret:@"Password" y:y labelled:YES], y += 54;
        _again = [self secret:@"Password again" y:y labelled:YES], y += 54;
        _computer = [self field:@"Computer name" y:y], y += 46;
        _accountTyped = _computerTyped = NO;
    }
    /* what was refused, and why: two lines kept for it, so nothing moves */
    y += 8;
    _message = [NSTextField wrappingLabelWithString:@""];
    _message.font = [NSFont systemFontOfSize:12];
    _message.frame = NSMakeRect(kPad - 2, y, kSheet - 2 * kPad + 4, 32);
    [_sheet addSubview:_message];
    y += 40;
    _restart = _system->power ? [self button:@"Restart" action:@selector(restart:)] : nil;
    _shutDown = _system->power ? [self button:@"Shut Down" action:@selector(shutDown:)] : nil;
    _go = [self button:_system->unlocking ? @"Unlock" : n ? @"Log In" : @"Create Account" action:@selector(go:)];
    _go.keyEquivalent = @"\r";
    [_restart setFrameOrigin:NSMakePoint(kPad, y)];
    [_shutDown setFrameOrigin:NSMakePoint(NSMaxX(_restart.frame) + 8, y)];
    [_go setFrameOrigin:NSMakePoint(kSheet - kPad - NSWidth(_go.frame), y)];
    y += NSHeight(_go.frame) + 22;

    [self placeSheet:y];
    [_window.contentView addSubview:_sheet];

    NSArray<NSView *> *order = n ? @[ _list, _who, _password, _go ] : @[ _full, _account, _password, _again, _computer, _go ];
    if (_system->power)
        order = [order arrayByAddingObjectsFromArray:@[ _restart, _shutDown ]];
    order = [order arrayByAddingObject:_keyboard];
    for (NSUInteger i = 0; i < order.count; i++)
        order[i].nextKeyView = order[(i + 1) % order.count];
    _window.initialFirstResponder = n ? _password : _full; /* (else the window finds an order of its own) */
    [_window makeFirstResponder:_window.initialFirstResponder];
    [self say:nil];
}

- (void)placeSheet:(CGFloat)height
{
    NSRect room = _window.contentView.bounds;
    room.size.height -= kStrip;
    _sheet.frame = NSMakeRect(floor(NSMidX(room) - kSheet / 2), floor(NSMidY(room) - height / 2), kSheet, height);
    [_sheet setNeedsDisplay:YES];
}

- (BOOL)isOther { return _list && !_people[_list.chosen][@"name"]; }

/* The field for an account's name comes and goes above the password. */
- (void)showWho:(BOOL)shown
{
    if (shown == !_who.hidden)
        return;
    _who.hidden = !shown;
    _who.stringValue = @"";
    CGFloat by = shown ? 34 : -34;
    for (NSView *v in [@[ _password, _message, _go ] arrayByAddingObjectsFromArray:_restart ? @[ _restart, _shutDown ] : @[]])
        [v setFrameOrigin:NSMakePoint(NSMinX(v.frame), NSMinY(v.frame) + by)];
    [self placeSheet:NSHeight(_sheet.frame) + by];
}

/* The chosen person's own appearance, once it's known; for a second at most, `wait` for it. (An account's name
   that was typed changes nothing: that would say whether there is one.) */
- (void)look:(double)wait
{
    NSString *name = _list ? _people[_list.chosen][@"name"] : nil;
    if (!_system->look)
        return;
    if (!name) { /* (not that of whoever was passed on the way here) */
        if (_list)
            [self wear:-1];
        return;
    }
    if (_looks[name])
        return [self wear:_looks[name].intValue];
    const struct login_system *system = _system;
    dispatch_semaphore_t known = dispatch_semaphore_create(0);
    dispatch_async(_looking, ^{
        int look = system->look(name.UTF8String);
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_looks[name] = @(look);
            if (self->_list && [self->_people[self->_list.chosen][@"name"] isEqual:name])
                [self wear:look];
        });
        dispatch_semaphore_signal(known);
    });
    if (wait > 0 && !dispatch_semaphore_wait(known, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(wait * NSEC_PER_SEC))))
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
}

- (void)wear:(int)look
{
    _window.appearance = look < 0 ? nil : [NSAppearance appearanceNamed:look ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua];
    FWSSetNight([_window.effectiveAppearance.name rangeOfString:@"Dark"].location != NSNotFound);
    [_strip setNeedsDisplay:YES];
}

/* One line at the sheet's message: what was refused, or that Caps Lock is on. */
- (void)say:(NSString *)text
{
    _said = text;
    _message.stringValue = text ?: _capsLock ? @"Caps Lock is on." : @"";
    if (text)
        NSAccessibilityPostNotificationWithUserInfo(_window, NSAccessibilityAnnouncementRequestedNotification,
                                                    @{NSAccessibilityAnnouncementKey : text});
}

- (void)capsLock:(BOOL)on
{
    _capsLock = on;
    [self say:_said];
}

- (void)move:(NSInteger)by { _list.chosen += by; }

- (void)choseSomeone
{
    [_password clear];
    [self say:nil];
    BOOL listed = [_window firstResponder] == _list;
    [self showWho:[self isOther]];
    if (!listed)
        [_window makeFirstResponder:[self isOther] ? _who : _password];
    [self look:0];
}

/* (in the order typed: a key that comes before the held ones are dealt with waits behind them) */
- (BOOL)hold:(NSEvent *)event
{
    if (!_busy && !_held.count)
        return NO;
    [_held addObject:event];
    return YES;
}

- (void)typeHeld
{
    while (!_busy && _held.count) {
        NSArray<NSEvent *> *typed = [_held copy];
        [_held removeAllObjects];
        for (NSEvent *event in typed)
            [_window sendEvent:event]; /* (held again, if one before it was a Return) */
    }
}

- (void)setBusy:(BOOL)busy
{
    _busy = busy;
    /* what's typed meanwhile is likely a password too */
    CGSSetSecureEventInput(0, busy || [[_window firstResponder] isKindOfClass:[SecretField class]]);
    if (!busy)
        dispatch_async(dispatch_get_main_queue(), ^{ [self typeHeld]; }); /* (once the keyboard is where it belongs) */
    _password.enabled = _again.enabled = _list.enabled = !busy;
    _keyboard.enabled = _go.enabled = _restart.enabled = _shutDown.enabled = _who.enabled = !busy;
    for (NSTextField *f in _full ? @[ _full, _account, _computer ] : @[])
        f.enabled = !busy;
}

- (void)go:(id)sender
{
    if (_busy)
        return;
    if (_full)
        [self createAccount];
    else
        [self logIn];
}

- (void)logIn
{
    BOOL other = [self isOther];
    NSString *typed = other ? [self trimmed:_who] : nil;
    if (other && !typed.length) {
        [_window makeFirstResponder:_who];
        return;
    }
    if ([_password isEmpty]) {
        [_window makeFirstResponder:_password];
        return;
    }
    char *name = strdup([other ? typed : _people[_list.chosen][@"name"] UTF8String]);
    const struct login_system *system = _system;
    SecretField *password = _password;
    [_window makeFirstResponder:nil];
    [self setBusy:YES];
    [self say:nil];
    dispatch_async(_work, ^{
        enum login_answer answer = system->check(name, [password bytes]);
        dispatch_async(dispatch_get_main_queue(), ^{
            [password clear];
            if (answer == LOGIN_YES) {
                [self->_held removeAllObjects];
                [self->_window orderOut:nil];
                system->begin(name);
                free(name);
                [NSApp stop:nil]; /* (the test's begin() comes back) */
                [NSApp postEvent:[NSEvent otherEventWithType:NSEventTypeApplicationDefined location:NSZeroPoint modifierFlags:0 timestamp:0
                                                windowNumber:0 context:nil subtype:0 data1:0 data2:0] atStart:YES];
                return;
            }
            free(name);
            [self setBusy:NO];
            [self say:answer == LOGIN_WRONG && other ? @"No account has that name and password."
                      : answer == LOGIN_WRONG ? @"That isn’t the password for this account."
                      : answer == LOGIN_CLOSED ? @"This account can’t log in now."
                                               : @"The password couldn’t be checked. The system log has the reason."];
            [self->_window makeFirstResponder:self->_password];
        });
    });
}

- (NSString *)trimmed:(NSTextField *)f { return [f.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]; }

- (void)refuse:(NSString *)why at:(NSResponder *)place
{
    [self say:why];
    [_window makeFirstResponder:place];
}

- (void)createAccount
{
    [_window makeFirstResponder:nil]; /* (what's being typed is the field's) */
    NSString *full = [self trimmed:_full], *account = [self trimmed:_account], *computer = [self trimmed:_computer];
    if (!full.length || [full rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@":,\n"]].location != NSNotFound)
        return [self refuse:full.length ? @"A full name can’t have a colon or a comma." : @"Give the full name of the person whose account this is." at:_full];
    if (!_system->account_name_valid(account.UTF8String))
        return [self refuse:@"An account name has lowercase letters, digits, “_”, “-” or “.”, and starts with a letter or “_”." at:_account];
    if (!at_password_is_acceptable([_password bytes])) {
        [_password clear], [_again clear];
        return [self refuse:[NSString stringWithFormat:@"Use a password of at least %d characters.", AT_PASSWORD_MIN] at:_password];
    }
    if (![_password isSameAs:_again]) {
        [_password clear], [_again clear];
        return [self refuse:@"The two passwords aren’t the same. Type both again." at:_password];
    }
    if (!computer.length)
        return [self refuse:@"Give the computer a name." at:_computer];
    [_again clear];
    [self setBusy:YES];
    [self say:@"Making the account…"];
    const struct login_system *system = _system;
    SecretField *password = _password;
    dispatch_async(_work, ^{
        char error[256] = "";
        BOOL made = system->create(full.UTF8String, account.UTF8String, [password bytes], computer.UTF8String, error, sizeof error);
        NSString *why = made || !error[0] ? nil : [NSString stringWithFormat:@"The account couldn’t be made: %s.", error];
        NSString *but = made && error[0] ? [NSString stringWithFormat:@"The account is ready, but it isn’t an administrator’s: %s.", error] : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            [password clear];
            [self setBusy:NO];
            if (why)
                return [self refuse:why at:self->_password];
            [self build];
            [self say:but ?: made ? @"The account is ready. Log in with its password." : @"An account was made in the meantime. Log in with it."];
        });
    });
}

/* The account and the computer are named after the person until someone names them otherwise. */
- (void)controlTextDidChange:(NSNotification *)n
{
    if (n.object == _account)
        _accountTyped = _account.stringValue.length > 0;
    else if (n.object == _computer)
        _computerTyped = _computer.stringValue.length > 0;
    else if (n.object == _full) {
        NSString *full = [self trimmed:_full];
        char name[64] = "";
        if (full.length)
            _system->suggest_name(full.UTF8String, name, sizeof name);
        if (!_accountTyped)
            _account.stringValue = @(name) ?: @"";
        if (!_computerTyped)
            _computer.stringValue = full.length ? [full stringByAppendingString:@"’s Finch"] : @"";
    }
    [self say:nil];
}

- (BOOL)control:(NSControl *)control textView:(NSTextView *)view doCommandBySelector:(SEL)command
{
    if (control == _who && (command == @selector(moveUp:) || command == @selector(moveDown:))) {
        [self move:command == @selector(moveUp:) ? -1 : 1];
        return YES;
    }
    if (command != @selector(insertNewline:))
        return NO;
    [self go:nil];
    return YES;
}

- (void)power:(BOOL)restart
{
    if (_busy)
        return;
    [self setBusy:YES];
    [self say:restart ? @"Restarting…" : @"Shutting down…"];
    int error = _system->power(restart);
    if (error) {
        [self setBusy:NO];
        [self say:[NSString stringWithFormat:@"The system wouldn’t: %s.", strerror(error)]];
    }
}

- (void)restart:(id)sender { [self power:YES]; }
- (void)shutDown:(id)sender { [self power:NO]; }

@end

void
login_window_run(const struct login_system *system, const char *say)
{
    NSApplication *app = [NSApplication sharedApplication];
    [app setActivationPolicy:NSApplicationActivationPolicyAccessory];
    [app finishLaunching];
    LoginScreen *screen = [[LoginScreen alloc] initWithSystem:system];
    [screen show];
    if (say)
        [screen say:@(say)];
    [app run];
}
