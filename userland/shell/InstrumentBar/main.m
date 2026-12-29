/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The Instrument Bar's process (docs/design/FIELDWORK.md): the two ends of the bar
 * along the top of the screen. The Finch mark, which opens the launcher, is on the
 * left; the clock, the network and the battery are on the right, in the technical
 * face. What's between belongs to the active app: it draws its own menus there
 * (AppKit's FinchMenuWindow.m, which leaves the ends alone while this process has
 * them: FWSSetInstruments), and this window's empty bar shows when no app has any.
 *
 * It says only what the system says: the network is the dynamic store's primary
 * interface (SystemConfiguration), the battery is IOKit's power sources. A Mac
 * without a battery shows none, and one that is offline says so.
 */
#import <Cocoa/Cocoa.h>
#import <IOKit/ps/IOPSKeys.h>
#import <IOKit/ps/IOPowerSources.h>
#import <SystemConfiguration/SystemConfiguration.h>
#include "../desktop.h"
#import "Session.h"

enum { kHeight = 24, kStart = 10, kPad = 9, kEnd = 14, kGap = 20, kRow = 32, kLauncherWidth = 380, kField = 46, kFoot = 26 };

static NSFont *
technical(CGFloat size, NSFontWeight weight)
{
    return [NSFont monospacedSystemFontOfSize:size weight:weight];
}

/* (over what is there: NSRectFill would put a translucent rule's colour down opaque) */
static void
fill(NSRect r)
{
    NSRectFillUsingOperation(r, NSCompositingOperationSourceOver);
}

static BOOL
is_night(void)
{
    return [[NSAppearance currentDrawingAppearance].name rangeOfString:@"Dark"].location != NSNotFound;
}

#pragma mark - What the system says

/* The network the Mac is using, if any. */
@interface Network : NSObject
@property BOOL known;                 /* the dynamic store answered */
@property (copy) NSString *interface; /* the primary interface, or nil: offline */
@property (copy) NSString *label, *name, *address, *router;
@end
@implementation Network
@end

static SCDynamicStoreRef store;

static NSDictionary *
stored(NSString *key)
{
    return CFBridgingRelease(SCDynamicStoreCopyValue(store, (__bridge CFStringRef)key));
}

static Network *
read_network(void)
{
    Network *n = [Network new];
    if (!store)
        return n;
    n.known = YES;
    for (NSString *family in @[ @"IPv4", @"IPv6" ]) {
        NSDictionary *global = stored([@"State:/Network/Global/" stringByAppendingString:family]);
        n.interface = global[@"PrimaryInterface"];
        if (!n.interface.length)
            continue;
        n.router = global[@"Router"];
        n.address = [stored([NSString stringWithFormat:@"State:/Network/Interface/%@/%@", n.interface, family])[@"Addresses"] firstObject];
        break;
    }
    if (!n.interface.length) {
        n.interface = nil;
        n.label = @"OFFLINE";
        return n;
    }
    /* (an interface configd has no type for, such as a tunnel, goes by its own name) */
    n.label = n.interface.uppercaseString;
    n.name = n.interface;
    NSArray *all = CFBridgingRelease(SCNetworkInterfaceCopyAll());
    for (id i in all) {
        SCNetworkInterfaceRef f = (__bridge SCNetworkInterfaceRef)i;
        if (![(__bridge NSString *)SCNetworkInterfaceGetBSDName(f) isEqualToString:n.interface])
            continue;
        NSString *type = (__bridge NSString *)SCNetworkInterfaceGetInterfaceType(f);
        if ([type isEqualToString:(__bridge NSString *)kSCNetworkInterfaceTypeIEEE80211])
            n.label = @"WI-FI";
        else if ([type isEqualToString:(__bridge NSString *)kSCNetworkInterfaceTypeEthernet])
            n.label = @"ETHERNET";
        n.name = (__bridge NSString *)SCNetworkInterfaceGetLocalizedDisplayName(f) ?: n.interface;
    }
    return n;
}

/* The internal battery, or nil. */
@interface Battery : NSObject
@property NSInteger percent;
@property BOOL onAdapter, charging, charged;
@property NSInteger minutes; /* to empty or to full; 0 while not known */
@end
@implementation Battery
@end

static Battery *
read_battery(void)
{
    id info = CFBridgingRelease(IOPSCopyPowerSourcesInfo());
    NSArray *list = info ? CFBridgingRelease(IOPSCopyPowerSourcesList((__bridge CFTypeRef)info)) : nil;
    for (id source in list) {
        NSDictionary *d = (__bridge NSDictionary *)IOPSGetPowerSourceDescription((__bridge CFTypeRef)info, (__bridge CFTypeRef)source);
        if (![d[@kIOPSTypeKey] isEqual:@kIOPSInternalBatteryType] || ![d[@kIOPSIsPresentKey] boolValue])
            continue;
        NSInteger max = [d[@kIOPSMaxCapacityKey] integerValue];
        if (max <= 0 || !d[@kIOPSCurrentCapacityKey])
            continue;
        Battery *b = [Battery new];
        b.percent = MAX(0, MIN(100, lround(100.0 * [d[@kIOPSCurrentCapacityKey] integerValue] / max)));
        b.onAdapter = [d[@kIOPSPowerSourceStateKey] isEqual:@kIOPSACPowerValue];
        b.charging = [d[@kIOPSIsChargingKey] boolValue];
        b.charged = [d[@kIOPSIsChargedKey] boolValue];
        b.minutes = MAX(0, [d[b.charging ? @kIOPSTimeToFullChargeKey : @kIOPSTimeToEmptyKey] integerValue]);
        return b;
    }
    return nil;
}

#pragma mark - The bar

typedef NS_ENUM(NSInteger, Part) { PartNone, PartMark, PartClock, PartNetwork, PartBattery };

@interface BarView : NSView
@property (copy) NSString *time;
@property (retain) Network *network;
@property (retain) Battery *battery;
@property (copy) void (^onMark)(void);
@property (copy) NSMenu * (^menuFor)(Part part);
@property (nonatomic) BOOL launcherShown;
- (void)layoutParts;
@end

@implementation BarView {
    NSRect _rects[5];
    Part _hovered, _lit;
}

- (instancetype)initWithFrame:(NSRect)frame
{
    if ((self = [super initWithFrame:frame]))
        [self addTrackingArea:[[NSTrackingArea alloc]
                                  initWithRect:NSZeroRect
                                       options:NSTrackingMouseEnteredAndExited | NSTrackingMouseMoved | NSTrackingActiveAlways |
                                               NSTrackingInVisibleRect
                                         owner:self userInfo:nil]];
    return self;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }

static NSDictionary *
style(NSFontWeight weight, NSColor *color)
{
    return @{NSFontAttributeName : technical(11, weight), NSForegroundColorAttributeName : color};
}

static CGFloat
width_of(NSString *s)
{
    return ceil([s sizeWithAttributes:style(NSFontWeightMedium, [NSColor labelColor])].width);
}

- (NSImage *)mark
{
    return [[NSBundle mainBundle] imageForResource:is_night() ? @"wordmark-dark" : @"wordmark"];
}

- (NSString *)textOf:(Part)part
{
    return part == PartClock ? _time : part == PartNetwork ? _network.label
         : part == PartBattery ? [NSString stringWithFormat:@"%ld%%", (long)_battery.percent] : nil;
}

/* From the right: the battery, the network, the clock. What there is nothing to say of takes no room. */
- (void)layoutParts
{
    CGFloat x = NSMaxX([self bounds]) - kEnd;
    for (Part p = PartBattery; p >= PartClock; p--) {
        _rects[p] = NSZeroRect;
        if ((p == PartBattery && !_battery) || (p == PartNetwork && !_network.known))
            continue;
        CGFloat w = width_of([self textOf:p]) + (p == PartNetwork ? 12 : p == PartBattery ? 28 : 0);
        x -= w;
        _rects[p] = NSMakeRect(x - kGap / 2, 0, w + kGap, kHeight);
        x -= kGap;
    }
    _rects[PartMark] = NSMakeRect(0, 0, kStart + 2 * kPad + ceil([self mark].size.width), kHeight);
    FWSSetInstruments(NSMaxX(_rects[PartMark]) + 1, NSMaxX([self bounds]) - NSMinX(_rects[PartClock]) + 4);
    [self setNeedsDisplay:YES];
}

- (void)setLauncherShown:(BOOL)shown
{
    _launcherShown = shown;
    [self setNeedsDisplay:YES];
}

static void
draw_battery(NSRect r, Battery *b, NSColor *ink)
{
    /* a cell, filled as far as it's charged; red as well as short when it runs low */
    NSRect cell = NSMakeRect(NSMinX(r), 7.5, 19, 9);
    [ink set];
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:cell xRadius:1.5 yRadius:1.5];
    [p stroke];
    fill(NSMakeRect(NSMaxX(cell) + 0.5, 10, 1.5, 4));
    if (b.percent <= 10 && !b.onAdapter)
        [[NSColor systemRedColor] setFill];
    fill(NSMakeRect(NSMinX(cell) + 2, 9.5, MAX(1, round(15 * b.percent / 100.0 * 2) / 2), 5));
    if (b.charging) {
        /* charging: a bolt, on a gap of slate */
        NSBezierPath *bolt = [NSBezierPath bezierPath];
        CGFloat x = NSMidX(cell);
        [bolt moveToPoint:NSMakePoint(x + 1.5, 5)];
        [bolt lineToPoint:NSMakePoint(x - 3.5, 12.8)];
        [bolt lineToPoint:NSMakePoint(x - 0.3, 12.8)];
        [bolt lineToPoint:NSMakePoint(x - 1.5, 19)];
        [bolt lineToPoint:NSMakePoint(x + 3.5, 11.2)];
        [bolt lineToPoint:NSMakePoint(x + 0.3, 11.2)];
        [bolt closePath];
        bolt.lineWidth = 2.5;
        [[NSColor controlBackgroundColor] setStroke];
        [bolt stroke];
        [ink setFill];
        [bolt fill];
    }
}

- (void)drawRect:(NSRect)dirty
{
    NSRect b = [self bounds];
    [[NSColor controlBackgroundColor] setFill];
    fill(b);
    for (Part p = PartMark; p <= PartBattery; p++) {
        /* open: a sage plate with an accent rule, as an open menu's title */
        if (NSIsEmptyRect(_rects[p]) || !(p == _lit || (p == PartMark && _launcherShown)))
            continue;
        [[NSColor selectedTextBackgroundColor] setFill];
        fill(_rects[p]);
        [[NSColor controlAccentColor] setFill];
        fill(NSMakeRect(NSMinX(_rects[p]) + 7, kHeight - 3, NSWidth(_rects[p]) - 14, 2));
    }
    [[NSColor separatorColor] setFill];
    fill(NSMakeRect(0, kHeight - 1, NSWidth(b), 1));
    fill(NSMakeRect(NSMaxX(_rects[PartMark]), 6, 1, kHeight - 12));

    NSImage *mark = [self mark];
    NSSize ms = mark.size;
    [mark drawInRect:NSMakeRect(kStart + kPad, floor((kHeight - ms.height) / 2), ms.width, ms.height) fromRect:NSZeroRect
           operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
    if (_hovered == PartMark && !_launcherShown) {
        [[NSColor secondaryLabelColor] setFill];
        fill(NSMakeRect(kStart + kPad, kHeight - 3, ms.width, 1));
    }
    for (Part p = PartClock; p <= PartBattery; p++) {
        if (NSIsEmptyRect(_rects[p]))
            continue;
        NSRect r = NSInsetRect(_rects[p], kGap / 2, 0);
        BOOL strong = p == PartClock || p == _hovered || p == _lit;
        NSColor *ink = strong ? [NSColor labelColor] : [NSColor secondaryLabelColor];
        if (p == PartNetwork) {
            /* a lamp: lit when there's a network, an empty ring when there's none */
            NSBezierPath *lamp = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(NSMinX(r) + 0.5, 9.5, 5, 5)];
            [(_network.interface ? [NSColor controlAccentColor] : ink) set];
            if (_network.interface)
                [lamp fill];
            [lamp stroke];
            r.origin.x += 12;
        } else if (p == PartBattery) {
            draw_battery(r, _battery, ink);
            r.origin.x += 28;
        }
        NSString *s = [self textOf:p];
        NSDictionary *a = style(NSFontWeightMedium, ink);
        [s drawAtPoint:NSMakePoint(NSMinX(r), floor((kHeight - [s sizeWithAttributes:a].height) / 2)) withAttributes:a];
    }
}

- (Part)partAt:(NSEvent *)event
{
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    for (Part i = PartMark; i <= PartBattery; i++)
        if (NSPointInRect(p, _rects[i]))
            return i;
    return PartNone;
}

- (void)hover:(Part)p
{
    if (p == _hovered)
        return;
    _hovered = p;
    [self setNeedsDisplay:YES];
}

- (void)mouseEntered:(NSEvent *)event { [self hover:[self partAt:event]]; }
- (void)mouseMoved:(NSEvent *)event { [self hover:[self partAt:event]]; }
- (void)mouseExited:(NSEvent *)event { [self hover:PartNone]; }

- (void)mouseDown:(NSEvent *)event
{
    Part p = [self partAt:event];
    if (p == PartMark) {
        _onMark();
        return;
    }
    NSMenu *menu = p == PartNone ? nil : _menuFor(p);
    if (!menu)
        return;
    _lit = p;
    [self setNeedsDisplay:YES];
    [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(NSMinX(_rects[p]), kHeight) inView:self];
    _lit = PartNone;
    [self setNeedsDisplay:YES];
}

- (BOOL)isAccessibilityElement { return YES; }
- (NSAccessibilityRole)accessibilityRole { return NSAccessibilityGroupRole; }
- (NSString *)accessibilityLabel { return @"Instrument Bar"; }

- (NSArray *)accessibilityChildren
{
    NSMutableArray *all = [NSMutableArray array];
    for (Part p = PartMark; p <= PartBattery; p++) {
        if (NSIsEmptyRect(_rects[p]))
            continue;
        NSString *label = p == PartMark ? @"Launcher"
                        : p == PartClock ? _time
                        : p == PartNetwork ? [@"Network: " stringByAppendingString:_network.name ?: @"offline"]
                        : [NSString stringWithFormat:@"Battery: %ld percent%@", (long)_battery.percent, _battery.charging ? @", charging" : @""];
        NSRect r = [[self window] convertRectToScreen:[self convertRect:_rects[p] toView:nil]];
        [all addObject:[NSAccessibilityElement accessibilityElementWithRole:NSAccessibilityButtonRole frame:r label:label parent:self]];
    }
    return all;
}

@end

#pragma mark - The launcher

@interface App : NSObject
@property (copy) NSString *name, *path;
@property (retain) NSImage *icon;
@property int request; /* not an app but a way to end the session (FWS_SESSION_*) */
@end
@implementation App
@end

/* Every app in the usual places, by name (or in the folders the Applications default lists). */
static NSArray<App *> *
installed_apps(void)
{
    NSArray *folders = [[NSUserDefaults standardUserDefaults] stringArrayForKey:@"Applications"]
        ?: @[ @"/Applications", @"/Applications/Utilities", @"/System/Applications", @"/System/Applications/Utilities",
              [NSHomeDirectory() stringByAppendingPathComponent:@"Applications"] ];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSMutableDictionary<NSString *, App *> *apps = [NSMutableDictionary dictionary];
    for (NSString *dir in folders)
        for (NSString *entry in [fm contentsOfDirectoryAtPath:dir error:NULL]) {
            if (![entry.pathExtension isEqualToString:@"app"])
                continue;
            App *a = [App new];
            a.path = [dir stringByAppendingPathComponent:entry];
            a.name = [[fm displayNameAtPath:a.path] stringByReplacingOccurrencesOfString:@".app" withString:@""];
            if (!apps[a.name])
                apps[a.name] = a;
        }
    return [apps.allValues sortedArrayUsingComparator:^(App *a, App *b) { return [a.name localizedCaseInsensitiveCompare:b.name]; }];
}

/* A ring, open at the top, with a stroke in the gap. */
static void
draw_power(NSPoint c)
{
    NSBezierPath *p = [NSBezierPath bezierPath];
    [p appendBezierPathWithArcWithCenter:c radius:6.5 startAngle:-50 endAngle:230];
    [p moveToPoint:NSMakePoint(c.x, c.y - 8.5)];
    [p lineToPoint:NSMakePoint(c.x, c.y - 1.5)];
    p.lineWidth = 1.5;
    p.lineCapStyle = NSLineCapStyleRound;
    [[NSColor labelColor] setStroke];
    [p stroke];
}

@interface LauncherList : NSView
@property (nonatomic, retain) NSArray<App *> *apps;
@property (nonatomic) NSInteger chosen;
@property (copy) void (^open)(App *app);
@end

@implementation LauncherList

- (instancetype)initWithFrame:(NSRect)frame
{
    if ((self = [super initWithFrame:frame]))
        [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect
                                                           options:NSTrackingMouseMoved | NSTrackingActiveAlways | NSTrackingInVisibleRect
                                                             owner:self userInfo:nil]];
    return self;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }

- (NSRect)rectOfRow:(NSInteger)i { return NSMakeRect(0, i * kRow, NSWidth([self bounds]), kRow); }

- (void)setApps:(NSArray<App *> *)apps
{
    _apps = apps;
    _chosen = 0;
    [self setFrameSize:NSMakeSize(NSWidth([self frame]), MAX(1, apps.count) * kRow)];
    [self scrollRectToVisible:[self rectOfRow:0]];
    [self setNeedsDisplay:YES];
}

- (void)setChosen:(NSInteger)i
{
    i = MAX(0, MIN((NSInteger)_apps.count - 1, i));
    if (i == _chosen)
        return;
    _chosen = i;
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirty
{
    NSDictionary *a = @{NSFontAttributeName : [NSFont systemFontOfSize:13], NSForegroundColorAttributeName : [NSColor labelColor]};
    if (!_apps.count) {
        NSDictionary *quiet = @{NSFontAttributeName : [NSFont systemFontOfSize:13],
                                NSForegroundColorAttributeName : [NSColor secondaryLabelColor]};
        [@"No app has that name" drawAtPoint:NSMakePoint(16, 8) withAttributes:quiet];
        return;
    }
    for (NSInteger i = MAX(0, (NSInteger)(NSMinY(dirty) / kRow)); i < (NSInteger)_apps.count && i * kRow < NSMaxY(dirty); i++) {
        NSRect r = [self rectOfRow:i];
        if (i == _chosen) {
            [[NSColor selectedTextBackgroundColor] setFill];
            fill(r);
            [[NSColor controlAccentColor] setFill];
            fill(NSMakeRect(0, NSMinY(r), 3, kRow));
        }
        App *app = _apps[i];
        if (app.request)
            draw_power(NSMakePoint(27, NSMinY(r) + kRow / 2));
        else if (!app.icon)
            app.icon = [[NSWorkspace sharedWorkspace] iconForFile:app.path];
        [app.icon drawInRect:NSMakeRect(16, NSMinY(r) + 5, 22, 22) fromRect:NSZeroRect
                   operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
        NSSize s = [app.name sizeWithAttributes:a];
        [app.name drawAtPoint:NSMakePoint(48, NSMinY(r) + floor((kRow - s.height) / 2)) withAttributes:a];
    }
}

- (NSInteger)rowAt:(NSEvent *)event { return (NSInteger)floor([self convertPoint:[event locationInWindow] fromView:nil].y / kRow); }
- (void)mouseMoved:(NSEvent *)event { [self setChosen:[self rowAt:event]]; }

- (void)mouseUp:(NSEvent *)event
{
    NSInteger i = [self rowAt:event];
    if (i >= 0 && i < (NSInteger)_apps.count && NSPointInRect([self convertPoint:[event locationInWindow] fromView:nil], [self bounds]))
        _open(_apps[i]);
}

- (void)mouseDown:(NSEvent *)event { [self setChosen:[self rowAt:event]]; }

@end

/* The keyboard comes to it while the user's app stays active. */
@interface LauncherPanel : NSPanel
@end
@implementation LauncherPanel
- (BOOL)canBecomeKeyWindow { return YES; }
@end

/* Who is logged in, at the launcher's foot: a menu to end the session. */
@interface SessionButton : NSView
@property (copy) NSString *name;
@property (copy) void (^chosen)(int request);
@property (copy) void (^left)(void); /* the keyboard goes back to the field */
@property (copy) void (^cancelled)(void);
@end
@implementation SessionButton {
    BOOL _open;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }

- (BOOL)becomeFirstResponder
{
    [self setNeedsDisplay:YES];
    return YES;
}

- (BOOL)resignFirstResponder
{
    [self setNeedsDisplay:YES];
    return YES;
}

- (NSDictionary *)style
{
    return @{NSFontAttributeName : technical(10, NSFontWeightMedium), NSForegroundColorAttributeName : [NSColor labelColor]};
}

- (CGFloat)width { return ceil([_name sizeWithAttributes:[self style]].width) + 27; }

- (void)drawRect:(NSRect)dirty
{
    NSRect b = [self bounds];
    if (_open) {
        [[NSColor selectedTextBackgroundColor] setFill];
        fill(b);
    }
    [_name drawAtPoint:NSMakePoint(7, floor((NSHeight(b) - [_name sizeWithAttributes:[self style]].height) / 2)) withAttributes:[self style]];
    NSBezierPath *arrow = [NSBezierPath bezierPath];
    CGFloat x = NSMaxX(b) - 14, y = NSMidY(b);
    [arrow moveToPoint:NSMakePoint(x, y - 1.5)];
    [arrow lineToPoint:NSMakePoint(x + 3.5, y + 2)];
    [arrow lineToPoint:NSMakePoint(x + 7, y - 1.5)];
    [[NSColor labelColor] setStroke];
    [arrow stroke];
    if ([[self window] firstResponder] == self) {
        NSBezierPath *ring = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b, 1, 1) xRadius:2 yRadius:2];
        ring.lineWidth = 2;
        [[NSColor controlAccentColor] setStroke];
        [ring stroke];
    }
}

- (void)choose:(NSMenuItem *)item { _chosen((int)item.tag); }
- (void)chooseLayout:(NSMenuItem *)item { session_set_layout(item.representedObject); }
- (void)lockAfter:(NSMenuItem *)item { session_set_idle(item.tag); }

- (void)showMenu
{
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Session"];
    for (int n = 0; n < 4; n++) {
        int r = kSessionRequests[n];
        BOOL keys = r == FWS_SESSION_LOCK || r == FWS_SESSION_LOG_OUT;
        NSMenuItem *i = [menu addItemWithTitle:session_title(r) action:@selector(choose:) keyEquivalent:keys ? @"q" : @""];
        i.keyEquivalentModifierMask = NSEventModifierFlagCommand | (r == FWS_SESSION_LOCK ? NSEventModifierFlagControl : NSEventModifierFlagShift);
        i.target = self;
        i.tag = r;
        if (n)
            continue;
        NSMenu *after = [[NSMenu alloc] initWithTitle:@"Lock After"];
        NSInteger now = session_idle();
        for (NSNumber *minutes in @[ @5, @10, @20, @60, @0 ]) {
            NSInteger m = minutes.integerValue;
            NSString *title = !m ? @"Never" : m == 60 ? @"1 Hour" : [NSString stringWithFormat:@"%ld Minutes", (long)m];
            NSMenuItem *choice = [after addItemWithTitle:title action:@selector(lockAfter:) keyEquivalent:@""];
            choice.target = self;
            choice.tag = m * 60;
            choice.state = now == m * 60 ? NSControlStateValueOn : NSControlStateValueOff;
        }
        [menu addItemWithTitle:@"Lock After" action:nil keyEquivalent:@""].submenu = after;
        [menu addItem:[NSMenuItem separatorItem]];
        [menu addItemWithTitle:@"Keyboard" action:nil keyEquivalent:@""].submenu = session_layouts(self, @selector(chooseLayout:));
        [menu addItem:[NSMenuItem separatorItem]];
    }
    _open = YES;
    [self setNeedsDisplay:YES];
    [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, NSHeight([self bounds])) inView:self];
    _open = NO;
    [self setNeedsDisplay:YES];
}

- (void)mouseDown:(NSEvent *)event { [self showMenu]; }

- (void)keyDown:(NSEvent *)event
{
    unichar c = event.characters.length ? [event.characters characterAtIndex:0] : 0;
    if (c == ' ' || c == '\r' || c == 3 || c == NSDownArrowFunctionKey)
        [self showMenu];
    else if (c == '\t' || c == NSBackTabCharacter || c == NSUpArrowFunctionKey)
        _left();
    else if (c == 0x1b)
        _cancelled();
    else
        [super keyDown:event];
}

- (BOOL)isAccessibilityElement { return YES; }
- (NSAccessibilityRole)accessibilityRole { return NSAccessibilityMenuButtonRole; }
- (NSString *)accessibilityLabel { return [_name stringByAppendingString:@": lock the screen, log out, restart or shut down"]; }

- (BOOL)accessibilityPerformPress
{
    dispatch_async(dispatch_get_main_queue(), ^{ [self showMenu]; });
    return YES;
}
@end

@interface LauncherBack : NSView
@property (copy) NSString *count;
@property BOOL session; /* the right end of the foot is the session's */
@end
@implementation LauncherBack
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty
{
    NSRect b = [self bounds];
    [[NSColor controlBackgroundColor] setFill];
    fill(b);
    [[NSColor separatorColor] setFill];
    fill(NSMakeRect(0, kField - 1, NSWidth(b), 1));
    fill(NSMakeRect(0, NSMaxY(b) - kFoot, NSWidth(b), 1));
    [[NSColor tertiaryLabelColor] setStroke];
    [NSBezierPath strokeRect:NSInsetRect(b, 0.5, 0.5)];
    NSDictionary *a = @{NSFontAttributeName : technical(10, NSFontWeightMedium),
                        NSForegroundColorAttributeName : [NSColor secondaryLabelColor]};
    CGFloat y = NSMaxY(b) - kFoot + 7;
    [_count drawAtPoint:NSMakePoint(16, y) withAttributes:a];
    if (_session)
        return;
    NSString *keys = @"RETURN OPENS";
    [keys drawAtPoint:NSMakePoint(NSMaxX(b) - 16 - ceil([keys sizeWithAttributes:a].width), y) withAttributes:a];
}
@end

#pragma mark - The process

@interface BarController : NSObject <NSApplicationDelegate, NSTextFieldDelegate>
@end

@implementation BarController {
    NSPanel *_panel;
    BarView *_bar;
    LauncherPanel *_launcher;
    LauncherBack *_back;
    LauncherList *_list;
    NSTextField *_field;
    SessionButton *_person;
    NSArray<App *> *_apps;
    NSDateFormatter *_clock;
    NSTimer *_tick;
}

- (void)refresh
{
    _bar.network = read_network();
    _bar.battery = read_battery();
    [_bar layoutParts];
}

/* The time, and a timer for the next minute. */
- (void)tick
{
    NSDate *now = [NSDate date];
    _bar.time = [_clock stringFromDate:now].uppercaseString;
    [_bar layoutParts];
    [_tick invalidate];
    NSTimeInterval next = 60 - fmod(now.timeIntervalSinceReferenceDate, 60) + 0.02;
    _tick = [NSTimer timerWithTimeInterval:next target:self selector:@selector(tick) userInfo:nil repeats:NO];
    [[NSRunLoop currentRunLoop] addTimer:_tick forMode:NSRunLoopCommonModes];
}

/* The day and the time, as the user's region writes them (12 or 24 hours). */
- (void)localeChanged:(NSNotification *)n
{
    NSLocale *locale = [NSLocale autoupdatingCurrentLocale];
    _clock = [NSDateFormatter new];
    _clock.locale = locale;
    _clock.dateFormat = [@"EEE d MMM  " stringByAppendingString:[NSDateFormatter dateFormatFromTemplate:@"jmm" options:0 locale:locale] ?: @"HH:mm"];
    [self tick];
}

static void
network_changed(SCDynamicStoreRef s, CFArrayRef keys, void *info)
{
    [(__bridge BarController *)info refresh];
}

static void
power_changed(void *info)
{
    [(__bridge BarController *)info refresh];
}

- (void)applicationDidFinishLaunching:(NSNotification *)n
{
    NSRect screen = [[NSScreen mainScreen] frame];
    NSRect frame = NSMakeRect(NSMinX(screen), NSMaxY(screen) - kHeight, NSWidth(screen), kHeight);
    _panel = [[NSPanel alloc] initWithContentRect:frame styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                          backing:NSBackingStoreBuffered defer:NO];
    _panel.title = @"Instrument Bar";
    _panel.level = NSMainMenuWindowLevel - 1; /* the active app's menus are over its middle */
    _panel.hasShadow = NO;
    _panel.hidesOnDeactivate = NO;
    _panel.collectionBehavior = NSWindowCollectionBehaviorStationary | NSWindowCollectionBehaviorCanJoinAllSpaces;
    _bar = [[BarView alloc] initWithFrame:NSMakeRect(0, 0, NSWidth(frame), kHeight)];
    __weak BarController *me = self;
    _bar.onMark = ^{ [me toggleLauncher]; };
    _bar.menuFor = ^NSMenu *(Part p) { return [me menuFor:p]; };
    _panel.contentView = _bar;

    SCDynamicStoreContext context = {.info = (__bridge void *)self};
    store = SCDynamicStoreCreate(NULL, CFSTR("org.finch.InstrumentBar"), network_changed, &context);
    if (store) {
        SCDynamicStoreSetNotificationKeys(store, NULL, (__bridge CFArrayRef) @[ @"State:/Network/Global/IPv[46]", @"State:/Network/Interface/.*/IPv[46]" ]);
        CFRunLoopSourceRef s = SCDynamicStoreCreateRunLoopSource(NULL, store, 0);
        if (s) {
            CFRunLoopAddSource(CFRunLoopGetMain(), s, kCFRunLoopCommonModes);
            CFRelease(s);
        }
    }
    CFRunLoopSourceRef power = IOPSNotificationCreateRunLoopSource(power_changed, (__bridge void *)self);
    if (power) {
        CFRunLoopAddSource(CFRunLoopGetMain(), power, kCFRunLoopCommonModes);
        CFRelease(power);
    }
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    for (NSNotificationName name in @[ NSCurrentLocaleDidChangeNotification, NSSystemTimeZoneDidChangeNotification, NSSystemClockDidChangeNotification ])
        [nc addObserver:self selector:@selector(localeChanged:) name:name object:nil];
    [nc addObserver:self selector:@selector(closeLauncher) name:@"FinchMouseDownOutsideNotification" object:nil];
    int token;
    notify_register_dispatch(FINCH_LAUNCHER_NOTIFICATION, &token, dispatch_get_main_queue(), ^(int t) { [me toggleLauncher]; });

    if (session_open())
        session_begin();
    /* the server's desktop is Day's or Night's with the user's apps */
    [NSApp addObserver:self forKeyPath:@"effectiveAppearance" options:NSKeyValueObservingOptionInitial context:NULL];
    [nc addObserver:self selector:@selector(screenLocked:) name:@"FinchScreenLockedNotification" object:nil];

    [self localeChanged:nil];
    [self refresh];
    [_panel orderFrontRegardless];
}

- (void)observeValueForKeyPath:(NSString *)path ofObject:(id)object change:(NSDictionary *)change context:(void *)context
{
    FWSSetNight([[NSApp effectiveAppearance].name rangeOfString:@"Dark"].location != NSNotFound);
}

/* As macOS tells the session's processes. (On the system's server only: a test's screen is nobody else's.) */
- (void)screenLocked:(NSNotification *)n
{
    BOOL locked = [n.userInfo[@"locked"] boolValue];
    if (locked)
        [self closeLauncher];
    if (!getenv(FWS_SOCKET_ENV))
        [[NSDistributedNotificationCenter defaultCenter] postNotificationName:locked ? @"com.apple.screenIsLocked" : @"com.apple.screenIsUnlocked"
                                                                       object:nil userInfo:nil deliverImmediately:YES];
}

/* What a part of the bar has to say in full. */
- (NSMenu *)menuFor:(Part)part
{
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    if (part == PartClock)
        [lines addObject:[NSDateFormatter localizedStringFromDate:[NSDate date] dateStyle:NSDateFormatterFullStyle timeStyle:NSDateFormatterNoStyle]];
    else if (part == PartNetwork) {
        Network *n = _bar.network;
        if (!n.interface)
            [lines addObject:@"Not connected to a network"];
        else
            [lines addObject:[n.name isEqualToString:n.interface] ? n.name : [NSString stringWithFormat:@"%@ (%@)", n.name, n.interface]];
        if (n.address)
            [lines addObject:[@"Address " stringByAppendingString:n.address]];
        if (n.router)
            [lines addObject:[@"Router " stringByAppendingString:n.router]];
    } else if (part == PartBattery) {
        Battery *b = _bar.battery;
        [lines addObject:b.charged ? @"Charged" : b.charging ? @"Charging" : b.onAdapter ? @"On the power adapter, not charging" : @"On battery power"];
        if (b.minutes)
            [lines addObject:[NSString stringWithFormat:@"%ld:%02ld until %@", (long)b.minutes / 60, (long)b.minutes % 60, b.charging ? @"full" : @"empty"]];
    }
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Instrument"];
    menu.autoenablesItems = NO;
    for (NSString *line in lines) {
        /* (nothing to choose, but to be read as easily as anything) */
        NSMenuItem *i = [menu addItemWithTitle:line action:nil keyEquivalent:@""];
        i.enabled = NO;
        i.attributedTitle = [[NSAttributedString alloc]
            initWithString:line attributes:@{NSFontAttributeName : [NSFont menuFontOfSize:0], NSForegroundColorAttributeName : [NSColor labelColor]}];
    }
    return menu;
}

#pragma mark - The launcher's life

- (void)toggleLauncher
{
    if (_launcher.visible)
        [self closeLauncher];
    else
        [self showLauncher];
}

- (void)showLauncher
{
    if (!_launcher) {
        NSRect r = NSMakeRect(0, 0, kLauncherWidth, 100);
        _launcher = [[LauncherPanel alloc] initWithContentRect:r styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                                       backing:NSBackingStoreBuffered defer:NO];
        _launcher.title = @"Launcher";
        _launcher.level = NSPopUpMenuWindowLevel;
        _launcher.hidesOnDeactivate = NO;
        _launcher.releasedWhenClosed = NO;
        _back = [[LauncherBack alloc] initWithFrame:r];
        _launcher.contentView = _back;
        _field = [NSTextField textFieldWithString:@""];
        _field.bezeled = NO;
        _field.drawsBackground = NO;
        _field.focusRingType = NSFocusRingTypeNone; /* (the caret shows it: the field is all there is to type in) */
        _field.font = [NSFont systemFontOfSize:17];
        _field.placeholderString = @"Open an app";
        _field.delegate = self;
        _field.accessibilityLabel = @"Open an app";
        [_back addSubview:_field];
        NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
        scroll.hasVerticalScroller = YES;
        scroll.drawsBackground = NO;
        scroll.identifier = @"list";
        _list = [[LauncherList alloc] initWithFrame:NSMakeRect(0, 0, kLauncherWidth - 2, 10)];
        __weak BarController *me = self;
        _list.open = ^(App *a) { [me open:a]; };
        scroll.documentView = _list;
        [_back addSubview:scroll];
        _person = [[SessionButton alloc] initWithFrame:NSZeroRect];
        _person.name = (NSFullUserName().length ? NSFullUserName() : NSUserName()).localizedUppercaseString;
        _person.chosen = ^(int request) { [me end:request]; };
        _person.left = ^{ [me typeAgain]; };
        _person.cancelled = ^{ [me closeLauncher]; };
        [_back addSubview:_person];
    }
    _apps = installed_apps();
    _field.stringValue = @"";
    NSRect visible = [[NSScreen mainScreen] visibleFrame];
    CGFloat rows = MAX(1, MIN((CGFloat)_apps.count, floor(MIN(NSHeight(visible) * 0.7, 420) / kRow)));
    CGFloat h = kField + rows * kRow + kFoot;
    /* (at the corner of the frame, where both marks are) */
    [_launcher setFrame:NSMakeRect(NSMinX(visible) + 8, NSMaxY(visible) - 8 - h, kLauncherWidth, h) display:NO];
    _back.frame = NSMakeRect(0, 0, kLauncherWidth, h);
    _field.frame = NSMakeRect(12, 12, kLauncherWidth - 24, 24);
    _list.enclosingScrollView.frame = NSMakeRect(1, kField, kLauncherWidth - 2, rows * kRow);
    _back.session = session_open();
    _person.hidden = !_back.session;
    CGFloat w = MIN([_person width], kLauncherWidth - 120);
    _person.frame = NSMakeRect(kLauncherWidth - 9 - w, h - kFoot + 3, w, kFoot - 5);
    [self filter];
    [_launcher makeKeyAndOrderFront:nil];
    [_launcher makeFirstResponder:_field];
    _bar.launcherShown = YES;
}

- (void)typeAgain { [_launcher makeFirstResponder:_field]; }

/* (once the menu, or the key that chose it, is done with) */
- (void)end:(int)request
{
    [self closeLauncher];
    dispatch_async(dispatch_get_main_queue(), ^{ session_ask(request, NO); });
}

/* Gone; the keyboard is the active app's again (the window server sees to that). */
- (void)closeLauncher
{
    if (!_launcher.visible)
        return;
    [_launcher orderOut:nil];
    _bar.launcherShown = NO;
}

/* Names that begin with what was typed, then those with a word that does, then those that have it anywhere. */
- (void)filter
{
    NSString *typed = [_field.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    NSStringCompareOptions loose = NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch;
    NSMutableArray *begin = [NSMutableArray array], *word = [NSMutableArray array], *have = [NSMutableArray array];
    for (App *a in _apps) {
        NSRange r = typed.length ? [a.name rangeOfString:typed options:loose] : NSMakeRange(0, 0);
        if (r.location == NSNotFound)
            continue;
        BOOL starts = [a.name rangeOfString:[@" " stringByAppendingString:typed] options:loose].location != NSNotFound;
        [r.location == 0 ? begin : starts ? word : have addObject:a];
    }
    NSArray *found = [[begin arrayByAddingObjectsFromArray:word] arrayByAddingObjectsFromArray:have];
    _back.count = [NSString stringWithFormat:@"%lu APP%s", (unsigned long)found.count, found.count == 1 ? "" : "S"];
    /* the ways to end the session are found by their beginnings, after the apps; the list shows them only then */
    for (int n = 0; n < 4 && _back.session && typed.length; n++)
        if ([session_title(kSessionRequests[n]) rangeOfString:typed options:loose | NSAnchoredSearch].location == 0) {
            App *a = [App new];
            a.name = session_title(kSessionRequests[n]);
            a.request = kSessionRequests[n];
            found = [found arrayByAddingObject:a];
        }
    _list.apps = found;
    [_back setNeedsDisplay:YES];
}

- (void)controlTextDidChange:(NSNotification *)n { [self filter]; }

- (BOOL)control:(NSControl *)control textView:(NSTextView *)view doCommandBySelector:(SEL)command
{
    if (command == @selector(moveDown:) || command == @selector(moveUp:)) {
        _list.chosen += command == @selector(moveDown:) ? 1 : -1;
        [_list scrollRectToVisible:[_list rectOfRow:_list.chosen]];
        return YES;
    }
    if (command == @selector(cancelOperation:)) {
        [self closeLauncher];
        return YES;
    }
    if ((command == @selector(insertTab:) || command == @selector(insertBacktab:)) && _back.session) {
        [_launcher makeFirstResponder:_person];
        return YES;
    }
    if (command == @selector(insertNewline:)) {
        if (_list.chosen < (NSInteger)_list.apps.count)
            [self open:_list.apps[_list.chosen]];
        return YES;
    }
    return NO;
}

- (void)open:(App *)a
{
    if (a.request) {
        [self end:a.request];
        return;
    }
    [self closeLauncher];
    /* (one that's running comes forward) */
    for (NSRunningApplication *r in [[NSWorkspace sharedWorkspace] runningApplications])
        if ([r.bundleURL.path isEqualToString:a.path])
            [r activateWithOptions:NSApplicationActivateAllWindows];
    [[NSWorkspace sharedWorkspace] openApplicationAtURL:[NSURL fileURLWithPath:a.path]
                                          configuration:[NSWorkspaceOpenConfiguration configuration]
                                      completionHandler:nil];
}

@end

int
main(int argc, const char **argv)
{
    @autoreleasepool {
        if (!desktop_join(FWS_ROLE_INSTRUMENT_BAR))
            return 0;
        NSApplication *app = [NSApplication sharedApplication];
        [app setActivationPolicy:NSApplicationActivationPolicyAccessory];
        BarController *c = [BarController new];
        app.delegate = c;
        [app run];
    }
    return 0;
}
