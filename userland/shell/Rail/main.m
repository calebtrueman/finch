/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The Rail: Fieldwork's strip down the left edge of the screen, in place of a
 * Dock (docs/design/FIELDWORK.md). From the top: the Finch mark (branding/), which
 * opens the launcher, the pinned apps, the other running apps, and the workbench
 * switcher at the bottom. It is part of the desktop's frame, so it never floats or
 * magnifies: a running app has a slim accent mark beside its icon, segmented by its
 * windows, and the name of what the pointer is on shows beside the Rail at once.
 * Clicking an icon opens or brings forward its app; dragging one above the rule pins
 * it there, and dragging a pinned one away unpins it. A window that covers the
 * Rail's place (full screen) makes it retract; the screen's left edge brings it back.
 *
 * Pinned apps are the Pinned default (app paths) of org.finch.Rail, or those of a
 * starting set that are installed. The apps shown are the window server's clients
 * with windows, so those of another login session aren't. The server says when
 * windows change (FWSWatchWindows): nothing is polled.
 */
#import <Cocoa/Cocoa.h>
#include <notify.h>

/* Finch's window server (userland/CoreGraphics) */
void FWSWatchWindows(bool on);

enum { kWidth = 48, kMark = 44, kSlot = 44, kIcon = 32, kBench = 30, kRule = 9, kTop = kMark + 6 };
enum { kNothing = -1, kLauncher = -2 }; /* what the pointer is on, if not an item */

/* (over what is there: NSRectFill would put a translucent rule's colour down opaque) */
static void
fill(NSRect r)
{
    NSRectFillUsingOperation(r, NSCompositingOperationSourceOver);
}

/* The technical face, for counts and workbenches. */
static NSFont *
technical(CGFloat size)
{
    return [NSFont monospacedSystemFontOfSize:size weight:NSFontWeightMedium];
}

@interface RailItem : NSObject
@property (copy) NSString *path;
@property (copy) NSString *name;
@property (retain) NSImage *icon;
@property (retain) NSRunningApplication *app;
@property NSUInteger windows;
@property BOOL pinned;
@property BOOL active;
@end

@implementation RailItem
@end

@class RailView;

/* What the view asks of its controller. */
@protocol RailActions
- (void)rail:(RailView *)view pointerIsOn:(NSInteger)what;   /* an item, kLauncher or kNothing */
- (void)railWasLeft:(RailView *)view;
- (void)showLauncher;
- (void)openItem:(RailItem *)item;
- (void)pin:(NSString *)path at:(NSUInteger)place;           /* before the pinned item now there */
- (void)unpin:(NSString *)path;
- (void)say:(NSString *)name detail:(NSString *)detail at:(CGFloat)y; /* beside the Rail; y down from its top */
- (void)carry:(NSImage *)icon to:(NSPoint)screenPoint;       /* what is dragged, or nil */
- (NSMenu *)menuForItem:(RailItem *)item;
@end

@interface RailView : NSView
@property (retain) NSArray<RailItem *> *items;
@property NSInteger bench;
@property (weak) id<RailActions> actions;
@property NSInteger hovered;
- (void)hover:(NSInteger)what;
- (NSRect)rectOfItem:(NSUInteger)i;
- (NSUInteger)firstUnpinned;
@end

@implementation RailView {
    NSInteger _pressed;       /* the item or mark held down, or kNothing */
    NSInteger _insertion;     /* where what is dragged would be pinned, or -1 */
    NSInteger _carried;       /* the item being dragged, or -1 */
}

- (instancetype)initWithFrame:(NSRect)frame
{
    if ((self = [super initWithFrame:frame])) {
        _hovered = _pressed = kNothing;
        _insertion = _carried = -1;
        [self addTrackingArea:[[NSTrackingArea alloc]
                                  initWithRect:NSZeroRect
                                       options:NSTrackingMouseEnteredAndExited | NSTrackingMouseMoved | NSTrackingActiveAlways |
                                               NSTrackingInVisibleRect
                                         owner:self userInfo:nil]];
        [self registerForDraggedTypes:@[ NSPasteboardTypeFileURL ]];
    }
    return self;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }

/* The Finch mark (branding/BRAND.md): the symbol as the brand generates it, Paper on Ink in Night. */
static void
draw_finch(NSRect box)
{
    BOOL night = [[NSAppearance currentDrawingAppearance].name rangeOfString:@"Dark"].location != NSNotFound;
    NSImage *mark = [[NSBundle mainBundle] imageForResource:night ? @"symbol-dark" : @"symbol"];
    NSRect r = NSMakeRect(floor(NSMidX(box) - 14), floor(NSMidY(box) - 14), 28, 28);
    [mark drawInRect:r fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
}

- (NSRect)rectOfItem:(NSUInteger)i
{
    return NSMakeRect(0, kTop + i * kSlot + (i >= [self firstUnpinned] ? kRule : 0), kWidth, kSlot);
}

- (NSUInteger)firstUnpinned
{
    NSUInteger n = 0;
    for (RailItem *it in _items)
        if (it.pinned)
            n++;
    return n;
}

- (NSRect)rectOfBench:(NSInteger)i
{
    NSRect b = [self bounds];
    return NSMakeRect(0, NSMaxY(b) - 10 - (3 - i) * kBench, kWidth, kBench);
}

/* Under the pointer: the outline of a plate; held down: the plate itself. */
- (void)drawPlateIn:(NSRect)r for:(NSInteger)what
{
    if (_carried >= 0 || (what != _hovered && what != _pressed))
        return;
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r, 0.5, 0.5) xRadius:3 yRadius:3];
    if (what == _pressed) {
        [[NSColor selectedContentBackgroundColor] setFill];
        [p fill];
    }
    [[NSColor secondaryLabelColor] setStroke];
    [p stroke];
}

- (void)drawRect:(NSRect)dirty
{
    NSRect b = [self bounds];
    [[NSColor controlBackgroundColor] setFill];
    fill(b);
    [[NSColor separatorColor] setFill];
    fill(NSMakeRect(NSMaxX(b) - 1, 0, 1, NSHeight(b)));
    [self drawPlateIn:NSMakeRect(4, 3, kWidth - 8, kMark - 6) for:kLauncher];
    draw_finch(NSMakeRect(0, 0, kWidth, kMark));
    [[NSColor separatorColor] setFill];
    fill(NSMakeRect(10, kMark, kWidth - 20, 1));
    NSUInteger firstUnpinned = [self firstUnpinned];
    for (NSUInteger i = 0; i < _items.count; i++) {
        RailItem *it = _items[i];
        NSRect r = [self rectOfItem:i];
        if (i == firstUnpinned && i > 0) {
            [[NSColor separatorColor] setFill];
            fill(NSMakeRect(14, NSMinY(r) - 5, kWidth - 28, 1));
        }
        [self drawPlateIn:NSMakeRect(6, NSMinY(r) + 3, kWidth - 10, kSlot - 6) for:(NSInteger)i];
        NSRect icon = NSMakeRect(floor(NSMidX(r) - kIcon / 2.0), floor(NSMidY(r) - kIcon / 2.0), kIcon, kIcon);
        [it.icon drawInRect:icon fromRect:NSZeroRect operation:NSCompositingOperationSourceOver
                   fraction:(NSInteger)i == _carried ? 0.35 : 1 respectFlipped:YES hints:nil];
        if (it.app) {
            /* the running mark: one segment per window, up to three */
            NSUInteger n = MAX(1, MIN(it.windows, 3));
            CGFloat total = 18, gap = 2, seg = (total - gap * (n - 1)) / n;
            [(it.active ? [NSColor controlAccentColor] : [NSColor secondaryLabelColor]) setFill];
            for (NSUInteger s = 0; s < n; s++)
                fill(NSMakeRect(2, NSMidY(r) - total / 2 + s * (seg + gap), 2, seg));
        }
    }
    if (_insertion >= 0) {
        /* what is dragged would go here */
        CGFloat y = kTop + _insertion * kSlot;
        [[NSColor controlAccentColor] setFill];
        fill(NSMakeRect(4, y - 1, kWidth - 8, 2));
    }
    /* the workbenches */
    NSDictionary *a = @{
        NSFontAttributeName : technical(11),
        NSForegroundColorAttributeName : [NSColor secondaryLabelColor],
    };
    [[NSColor separatorColor] setFill];
    fill(NSMakeRect(10, NSMinY([self rectOfBench:0]) - 6, kWidth - 20, 1));
    for (NSInteger i = 0; i < 3; i++) {
        NSRect r = [self rectOfBench:i];
        NSString *label = [NSString stringWithFormat:@"%02ld", (long)i + 1];
        NSMutableDictionary *attrs = [a mutableCopy];
        if (i == _bench)
            attrs[NSForegroundColorAttributeName] = [NSColor labelColor];
        NSSize s = [label sizeWithAttributes:attrs];
        [label drawAtPoint:NSMakePoint(floor(NSMidX(r) - s.width / 2), floor(NSMidY(r) - s.height / 2)) withAttributes:attrs];
        if (i == _bench) {
            [[NSColor controlAccentColor] setFill];
            fill(NSMakeRect(floor(NSMidX(r) - s.width / 2), floor(NSMidY(r) + s.height / 2) + 1, ceil(s.width), 2));
        }
    }
}

#pragma mark - The pointer

- (NSInteger)whatIsAt:(NSPoint)p
{
    if (!NSPointInRect(p, [self bounds]))
        return kNothing;
    if (p.y < kMark)
        return kLauncher;
    for (NSUInteger i = 0; i < _items.count; i++)
        if (NSPointInRect(p, [self rectOfItem:i]))
            return (NSInteger)i;
    return kNothing;
}

- (NSPoint)pointOf:(NSEvent *)event { return [self convertPoint:[event locationInWindow] fromView:nil]; }

- (void)hover:(NSInteger)what
{
    if (what != _hovered) {
        _hovered = what;
        [self setNeedsDisplay:YES];
    }
    [_actions rail:self pointerIsOn:what];
}

- (void)mouseEntered:(NSEvent *)event { [self hover:[self whatIsAt:[self pointOf:event]]]; }
- (void)mouseMoved:(NSEvent *)event { [self hover:[self whatIsAt:[self pointOf:event]]]; }

- (void)mouseExited:(NSEvent *)event
{
    [self hover:kNothing];
    [_actions railWasLeft:self];
}

/* Where an app dropped at a point would be pinned: before the pinned item there, or after the last; or -1. */
- (NSInteger)insertionAt:(NSPoint)p
{
    NSInteger pinned = (NSInteger)[self firstUnpinned];
    if (p.x < 0 || p.x > kWidth + kSlot / 2 || p.y < 0 || p.y > kTop + pinned * kSlot + kSlot / 2)
        return -1;
    return MAX(0, MIN(pinned, (NSInteger)floor((p.y - kTop) / kSlot + 0.5)));
}

- (void)setInsertion:(NSInteger)i
{
    if (i == _insertion)
        return;
    _insertion = i;
    [self setNeedsDisplay:YES];
}

- (void)mouseDown:(NSEvent *)event
{
    NSPoint start = [self pointOf:event];
    for (NSInteger i = 0; i < 3; i++)
        if (NSPointInRect(start, [self rectOfBench:i])) {
            _bench = i;
            [[NSUserDefaults standardUserDefaults] setInteger:i forKey:@"Workbench"];
            [self setNeedsDisplay:YES];
            return;
        }
    NSInteger what = [self whatIsAt:start];
    if (what == kNothing)
        return;
    if (what == kLauncher) {
        [_actions showLauncher];
        return;
    }
    /* (the items may change while the button is down: this one is kept by its path) */
    RailItem *item = _items[what];
    _pressed = what;
    [self setNeedsDisplay:YES];
    BOOL dragging = NO, cancelled = NO;
    NSPoint p = start;
    for (;;) {
        NSEvent *e = [[self window] nextEventMatchingMask:NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp | NSEventMaskKeyDown];
        if (e.type == NSEventTypeKeyDown) {
            if (dragging && e.keyCode == 53) {
                cancelled = YES;
                break;
            }
            continue;
        }
        p = [self pointOf:e];
        if (!dragging && hypot(p.x - start.x, p.y - start.y) >= 4) {
            dragging = YES;
            _pressed = kNothing;
        }
        if (dragging) {
            _carried = -1;
            for (NSUInteger i = 0; i < _items.count; i++)
                if ([_items[i].path isEqualToString:item.path])
                    _carried = (NSInteger)i;
            NSInteger to = [self insertionAt:p];
            [self setInsertion:to];
            [_actions carry:item.icon to:[NSEvent mouseLocation]];
            [_actions say:item.pinned && to < 0 ? @"Unpin" : to >= 0 && !item.pinned ? @"Pin" : nil detail:nil at:p.y];
            [self setNeedsDisplay:YES];
        } else {
            NSInteger now = [self whatIsAt:p] == what ? what : kNothing;
            if (now != _pressed) {
                _pressed = now;
                [self setNeedsDisplay:YES];
            }
        }
        if (e.type == NSEventTypeLeftMouseUp)
            break;
    }
    NSInteger to = _insertion;
    _pressed = kNothing;
    _carried = -1;
    [self setInsertion:-1];
    [self setNeedsDisplay:YES];
    [_actions carry:nil to:NSZeroPoint];
    if (dragging) {
        if (!cancelled && to >= 0)
            [_actions pin:item.path at:(NSUInteger)to];
        else if (!cancelled && item.pinned)
            [_actions unpin:item.path];
    } else if ([self whatIsAt:p] == what)
        [_actions openItem:item];
    [self hover:[self whatIsAt:p]];
    if (!NSPointInRect(p, [self bounds]))
        [_actions railWasLeft:self];
}

- (void)rightMouseDown:(NSEvent *)event
{
    NSInteger what = [self whatIsAt:[self pointOf:event]];
    if (what < 0)
        return;
    [_actions rail:self pointerIsOn:kNothing];
    [[_actions menuForItem:_items[what]] popUpMenuPositioningItem:nil
                                                       atLocation:NSMakePoint(kWidth, NSMinY([self rectOfItem:what]))
                                                           inView:self];
}

#pragma mark - Apps dropped from elsewhere

static NSArray<NSString *> *
apps_dragged(id<NSDraggingInfo> info)
{
    NSMutableArray *apps = [NSMutableArray array];
    for (NSURL *u in [[info draggingPasteboard] readObjectsForClasses:@[ [NSURL class] ]
                                                              options:@{NSPasteboardURLReadingFileURLsOnlyKey : @YES}])
        if ([u.pathExtension isEqualToString:@"app"])
            [apps addObject:u.path];
    return apps;
}

- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)info { return [self draggingUpdated:info]; }

- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)info
{
    NSPoint p = [self convertPoint:[info draggingLocation] fromView:nil];
    [self setInsertion:apps_dragged(info).count ? [self insertionAt:p] : -1];
    return _insertion >= 0 ? ([info draggingSourceOperationMask] & (NSDragOperationLink | NSDragOperationGeneric | NSDragOperationCopy))
                           : NSDragOperationNone;
}

- (void)draggingExited:(id<NSDraggingInfo>)info { [self setInsertion:-1]; }

- (BOOL)performDragOperation:(id<NSDraggingInfo>)info
{
    NSInteger to = _insertion;
    [self setInsertion:-1];
    if (to < 0)
        return NO;
    for (NSString *path in [apps_dragged(info) reverseObjectEnumerator])
        [_actions pin:path at:(NSUInteger)to];
    return YES;
}

#pragma mark - Accessibility

- (BOOL)isAccessibilityElement { return YES; }
- (NSAccessibilityRole)accessibilityRole { return NSAccessibilityListRole; }
- (NSString *)accessibilityLabel { return @"Rail"; }

- (NSArray *)accessibilityChildren
{
    NSMutableArray *all = [NSMutableArray array];
    for (NSUInteger i = 0; i < _items.count; i++) {
        NSRect r = [[self window] convertRectToScreen:[self convertRect:[self rectOfItem:i] toView:nil]];
        [all addObject:[NSAccessibilityElement accessibilityElementWithRole:NSAccessibilityButtonRole frame:r
                                                                      label:_items[i].name parent:self]];
    }
    return all;
}

@end

/* A name, and a count in the technical face, on a small plate of slate. */
@interface RailLabel : NSView
@property (copy) NSString *name, *detail;
@end

@implementation RailLabel

- (NSDictionary *)nameStyle
{
    return @{NSFontAttributeName : [NSFont systemFontOfSize:13 weight:NSFontWeightMedium],
             NSForegroundColorAttributeName : [NSColor labelColor]};
}

- (NSDictionary *)detailStyle
{
    return @{NSFontAttributeName : technical(10), NSForegroundColorAttributeName : [NSColor secondaryLabelColor]};
}

- (NSSize)fittingSize
{
    NSSize n = [_name sizeWithAttributes:[self nameStyle]];
    NSSize d = _detail ? [_detail sizeWithAttributes:[self detailStyle]] : NSZeroSize;
    return NSMakeSize(ceil(n.width) + (_detail ? ceil(d.width) + 10 : 0) + 20, 28);
}

- (void)drawRect:(NSRect)dirty
{
    NSRect b = [self bounds];
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b, 0.5, 0.5) xRadius:3 yRadius:3];
    [[NSColor controlBackgroundColor] setFill];
    [p fill];
    [[NSColor tertiaryLabelColor] setStroke];
    [p stroke];
    NSSize n = [_name sizeWithAttributes:[self nameStyle]];
    [_name drawAtPoint:NSMakePoint(10, floor((NSHeight(b) - n.height) / 2)) withAttributes:[self nameStyle]];
    if (_detail) {
        NSSize d = [_detail sizeWithAttributes:[self detailStyle]];
        [_detail drawAtPoint:NSMakePoint(NSMaxX(b) - 10 - ceil(d.width), floor((NSHeight(b) - d.height) / 2))
              withAttributes:[self detailStyle]];
    }
}

@end

@interface RailController : NSObject <NSApplicationDelegate, RailActions>
@property (retain) NSPanel *panel;
@property (retain) RailView *view;
@end

@implementation RailController {
    NSPanel *_labelPanel, *_carryPanel;
    RailLabel *_label;
    NSImageView *_carryView;
    NSDictionary<NSNumber *, NSNumber *> *_counts;
    BOOL _covered;      /* a full-screen window is in the Rail's place */
    BOOL _revealed;     /* and the pointer brought the Rail back over it */
    CGFloat _shift;     /* how far the Rail is off the screen's edge, 0 to kWidth */
    NSTimer *_slide, *_leaving;
}

static NSArray<NSString *> *
pinned_paths(void)
{
    NSArray *pins = [[NSUserDefaults standardUserDefaults] arrayForKey:@"Pinned"];
    if (pins) /* (none, if the user unpinned them all) */
        return pins;
    NSMutableArray *found = [NSMutableArray array];
    for (NSString *name in @[ @"Finder", @"TextEdit", @"Terminal", @"Calculator", @"Image Capture", @"Stickies" ])
        for (NSString *dir in @[ @"/Applications", @"/System/Applications", @"/System/Applications/Utilities",
                                 @"/System/Library/CoreServices" ]) {
            NSString *p = [[dir stringByAppendingPathComponent:name] stringByAppendingPathExtension:@"app"];
            if ([[NSFileManager defaultManager] fileExistsAtPath:p]) {
                [found addObject:p];
                break;
            }
        }
    return found;
}

/*
 * The window server's clients that have windows, and how many each has on the screen
 * as ordinary ones. *covered: the active app's frontmost window lies over the Rail's
 * place, from the screen's one side to the other and down to its bottom.
 */
static NSDictionary<NSNumber *, NSNumber *> *
window_counts(BOOL *covered)
{
    NSMutableDictionary *counts = [NSMutableDictionary dictionary];
    NSRect screen = [[NSScreen mainScreen] frame];
    BOOL front = YES;
    *covered = NO;
    CFArrayRef list = CGWindowListCopyWindowInfo(kCGWindowListOptionAll | kCGWindowListExcludeDesktopElements, kCGNullWindowID);
    for (NSDictionary *w in (__bridge NSArray *)list) {
        NSNumber *pid = w[(id)kCGWindowOwnerPID];
        if (!pid)
            continue;
        BOOL ordinary = [w[(id)kCGWindowIsOnscreen] boolValue] && [w[(id)kCGWindowLayer] integerValue] == 0;
        counts[pid] = @([counts[pid] unsignedIntegerValue] + (ordinary ? 1 : 0));
        if (!ordinary || !front)
            continue;
        front = NO;
        CGRect r;
        if (CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)w[(id)kCGWindowBounds], &r))
            *covered = CGRectGetMinX(r) <= 0 && CGRectGetMaxX(r) >= NSWidth(screen) && CGRectGetMaxY(r) >= NSHeight(screen);
    }
    if (list)
        CFRelease(list);
    return counts;
}

- (void)refresh
{
    NSWorkspace *ws = [NSWorkspace sharedWorkspace];
    BOOL covered;
    NSDictionary *counts = window_counts(&covered);
    [self setCovered:covered];
    NSMutableArray *items = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    NSMutableArray<NSRunningApplication *> *running = [NSMutableArray array];
    for (NSNumber *pid in [counts.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        NSRunningApplication *a = [NSRunningApplication runningApplicationWithProcessIdentifier:pid.intValue];
        if (a && !a.terminated)
            [running addObject:a];
    }
    for (NSString *path in pinned_paths()) {
        if (![[NSFileManager defaultManager] fileExistsAtPath:path])
            continue; /* (kept in the list: its disk may come back) */
        RailItem *it = [RailItem new];
        it.path = path;
        it.pinned = YES;
        for (NSRunningApplication *a in running)
            if ([a.bundleURL.path isEqualToString:path])
                it.app = a;
        [seen addObject:path];
        [items addObject:it];
    }
    for (NSRunningApplication *a in running) {
        NSString *path = a.bundleURL.path;
        if (!path || [seen containsObject:path] || a.activationPolicy != NSApplicationActivationPolicyRegular ||
            a.processIdentifier == getpid())
            continue;
        RailItem *it = [RailItem new];
        it.path = path;
        it.app = a;
        [seen addObject:path];
        [items addObject:it];
    }
    for (RailItem *it in items)
        it.active = it.app.active;
    BOOL changed = items.count != _view.items.count;
    for (NSUInteger i = 0; !changed && i < items.count; i++) {
        RailItem *x = items[i], *y = _view.items[i];
        NSUInteger wx = x.app ? [counts[@(x.app.processIdentifier)] unsignedIntegerValue] : 0;
        changed = ![x.path isEqualToString:y.path] || x.app.processIdentifier != y.app.processIdentifier ||
                  wx != y.windows || x.pinned != y.pinned || x.active != y.active;
    }
    for (RailItem *it in items) {
        it.windows = it.app ? [counts[@(it.app.processIdentifier)] unsignedIntegerValue] : 0;
        it.icon = [ws iconForFile:it.path];
        it.name = [[NSFileManager defaultManager] displayNameAtPath:it.path];
    }
    if (changed || !_view.items) {
        _view.items = items;
        if (_view.hovered >= (NSInteger)items.count)
            [_view hover:kNothing];
        [_view setNeedsDisplay:YES];
    }
}

- (void)applicationDidFinishLaunching:(NSNotification *)n
{
    NSRect screen = [[NSScreen mainScreen] frame];
    CGFloat bar = NSMaxY(screen) - NSMaxY([[NSScreen mainScreen] visibleFrame]);
    NSRect frame = NSMakeRect(NSMinX(screen), NSMinY(screen), kWidth, NSHeight(screen) - bar);
    _panel = [[NSPanel alloc] initWithContentRect:frame styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                          backing:NSBackingStoreBuffered defer:NO];
    [_panel setLevel:kCGDockWindowLevel];
    [_panel setHasShadow:NO];
    [_panel setHidesOnDeactivate:NO];
    [_panel setCollectionBehavior:NSWindowCollectionBehaviorStationary | NSWindowCollectionBehaviorCanJoinAllSpaces];
    _view = [[RailView alloc] initWithFrame:NSMakeRect(0, 0, kWidth, NSHeight(frame))];
    _view.actions = self;
    _view.bench = [[NSUserDefaults standardUserDefaults] integerForKey:@"Workbench"];
    [_panel setContentView:_view];
    [self refresh];
    [_panel orderFrontRegardless];
    /* (the Dock's requests, as CoreDockSendNotification posts them: Apple's Apps app asks
       for Launchpad, which the Rail answers with its launcher) */
    int token;
    notify_register_dispatch("org.finch.dock.com.apple.launchpad.toggle", &token, dispatch_get_main_queue(), ^(int t) {
      [self showLauncher];
    });
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(windowsChanged:)
                                                 name:@"FinchWindowsChangedNotification" object:nil];
    FWSWatchWindows(true);
    [self refresh];
}

/* (a run of changes, as while a window is dragged, is looked at once) */
- (void)windowsChanged:(NSNotification *)n
{
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(refresh) object:nil];
    [self performSelector:@selector(refresh) withObject:nil afterDelay:0.05 inModes:@[ NSRunLoopCommonModes ]];
}

#pragma mark - Beside the Rail

static NSPanel *
floating_panel(NSView *content)
{
    NSPanel *p = [[NSPanel alloc] initWithContentRect:[content frame]
                                            styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                              backing:NSBackingStoreBuffered defer:NO];
    p.level = kCGDockWindowLevel + 1;
    p.opaque = NO;
    p.backgroundColor = [NSColor clearColor];
    p.hasShadow = NO;
    p.hidesOnDeactivate = NO;
    p.ignoresMouseEvents = YES;
    p.releasedWhenClosed = NO;
    p.contentView = content;
    return p;
}

- (void)say:(NSString *)name detail:(NSString *)detail at:(CGFloat)y
{
    if (!name) {
        [_labelPanel orderOut:nil];
        return;
    }
    if (!_labelPanel) {
        _label = [[RailLabel alloc] initWithFrame:NSMakeRect(0, 0, 10, 28)];
        _labelPanel = floating_panel(_label);
        _labelPanel.title = @"Rail label";
    }
    _label.name = name;
    _label.detail = detail;
    NSSize s = [_label fittingSize];
    NSRect rail = [_panel frame];
    CGFloat x = MAX(kWidth, _carryPanel.visible ? NSMaxX([_carryPanel frame]) : 0) + 6;
    [_labelPanel setFrame:NSMakeRect(floor(x), floor(NSMaxY(rail) - y - s.height / 2), s.width, s.height) display:NO];
    [_label setNeedsDisplay:YES];
    [_labelPanel orderFrontRegardless];
}

- (void)carry:(NSImage *)icon to:(NSPoint)p
{
    if (!icon) {
        [_carryPanel orderOut:nil];
        [_labelPanel orderOut:nil];
        return;
    }
    if (!_carryPanel) {
        _carryView = [[NSImageView alloc] initWithFrame:NSMakeRect(0, 0, kIcon, kIcon)];
        _carryView.imageScaling = NSImageScaleProportionallyUpOrDown;
        _carryPanel = floating_panel(_carryView);
        _carryPanel.level = kCGDockWindowLevel + 2;
    }
    _carryView.image = icon;
    /* (beside the pointer: the rule where it would go shows) */
    [_carryPanel setFrameOrigin:NSMakePoint(floor(p.x) + 4, floor(p.y - kIcon / 2))];
    [_carryPanel orderFrontRegardless];
}

- (void)rail:(RailView *)view pointerIsOn:(NSInteger)what
{
    [_leaving invalidate];
    _leaving = nil;
    if (_covered && !_revealed) {
        _revealed = YES;
        [self slide];
    }
    if (what == kLauncher)
        [self say:@"Apps" detail:nil at:kMark / 2];
    else if (what >= 0 && what < (NSInteger)view.items.count) {
        RailItem *it = view.items[what];
        NSString *detail = it.windows ? [NSString stringWithFormat:@"%lu WINDOW%s", (unsigned long)it.windows, it.windows == 1 ? "" : "S"]
                                      : it.app ? @"RUNNING" : nil;
        [self say:it.name detail:detail at:NSMidY([view rectOfItem:(NSUInteger)what])];
    } else
        [self say:nil detail:nil at:0];
}

#pragma mark - Retracting

- (void)setCovered:(BOOL)covered
{
    if (covered == _covered)
        return;
    _covered = covered;
    _revealed = NO;
    [self slide];
}

- (void)railWasLeft:(RailView *)view
{
    if (!_revealed)
        return;
    [_leaving invalidate];
    __weak RailController *me = self;
    _leaving = [NSTimer timerWithTimeInterval:0.3 repeats:NO block:^(NSTimer *t) { [me goBack]; }];
    [[NSRunLoop currentRunLoop] addTimer:_leaving forMode:NSRunLoopCommonModes];
}

- (void)goBack
{
    _revealed = NO;
    [self slide];
}

/* Off the edge, all but a point that the pointer finds and nobody sees. */
- (void)place:(CGFloat)shift
{
    _shift = shift;
    NSRect f = [_panel frame];
    f.origin.x = -MIN(shift, kWidth - 1);
    [_panel setFrameOrigin:f.origin];
    [_panel setAlphaValue:shift >= kWidth ? 0 : 1];
}

- (void)slide
{
    CGFloat from = _shift, to = _covered && !_revealed ? kWidth : 0;
    [_slide invalidate];
    _slide = nil;
    if (to > 0)
        [self say:nil detail:nil at:0];
    if ([[NSWorkspace sharedWorkspace] accessibilityDisplayShouldReduceMotion]) {
        [self place:to];
        return;
    }
    NSTimeInterval began = [NSProcessInfo processInfo].systemUptime;
    __weak RailController *me = self;
    _slide = [NSTimer timerWithTimeInterval:1 / 120. repeats:YES block:^(NSTimer *t) {
      double x = MIN(1, ([NSProcessInfo processInfo].systemUptime - began) / 0.12);
      [me place:x >= 1 ? to : round(from + (to - from) * (1 - (1 - x) * (1 - x)))];
      if (x >= 1)
          [t invalidate];
    }];
    [[NSRunLoop currentRunLoop] addTimer:_slide forMode:NSRunLoopCommonModes];
}

#pragma mark - What the items do

/* Forward, if it has windows; otherwise opened, which asks a running app for one. */
- (void)openItem:(RailItem *)it
{
    if (it.app)
        [it.app activateWithOptions:NSApplicationActivateAllWindows];
    if (!it.app || !it.windows)
        [[NSWorkspace sharedWorkspace] openApplicationAtURL:[NSURL fileURLWithPath:it.path]
                                              configuration:[NSWorkspaceOpenConfiguration configuration]
                                          completionHandler:nil];
}

- (void)setPins:(NSArray<NSString *> *)pins
{
    [[NSUserDefaults standardUserDefaults] setObject:pins forKey:@"Pinned"];
    [self refresh];
}

- (void)pin:(NSString *)path at:(NSUInteger)place
{
    NSMutableArray *pins = [pinned_paths() mutableCopy];
    /* (by the item it goes before: pins whose app is missing aren't shown) */
    NSString *before = nil, *after = nil;
    for (NSUInteger i = place; i < [_view firstUnpinned] && !before; i++)
        if (![_view.items[i].path isEqualToString:path])
            before = _view.items[i].path;
    for (NSUInteger i = 0; i < MIN(place, [_view firstUnpinned]); i++)
        if (![_view.items[i].path isEqualToString:path])
            after = _view.items[i].path;
    [pins removeObject:path];
    NSUInteger at = before ? [pins indexOfObject:before] : after ? [pins indexOfObject:after] + 1 : 0;
    [pins insertObject:path atIndex:MIN(at, pins.count)];
    [self setPins:pins];
}

- (void)unpin:(NSString *)path
{
    NSMutableArray *pins = [pinned_paths() mutableCopy];
    [pins removeObject:path];
    [self setPins:pins];
}

- (NSMenu *)menuForItem:(RailItem *)it
{
    NSMenu *menu = [[NSMenu alloc] initWithTitle:it.name];
    NSMutableArray<NSMenuItem *> *all = [NSMutableArray array];
    [all addObject:[menu addItemWithTitle:it.app ? @"Show" : @"Open" action:@selector(openFromMenu:) keyEquivalent:@""]];
    [all addObject:[menu addItemWithTitle:it.pinned ? @"Unpin from Rail" : @"Pin to Rail" action:@selector(togglePin:) keyEquivalent:@""]];
    if (it.app) {
        [menu addItem:[NSMenuItem separatorItem]];
        [all addObject:[menu addItemWithTitle:@"Quit" action:@selector(quit:) keyEquivalent:@""]];
    }
    for (NSMenuItem *i in all) {
        i.target = self;
        i.representedObject = it;
    }
    return menu;
}

- (void)openFromMenu:(NSMenuItem *)i { [self openItem:i.representedObject]; }
- (void)quit:(NSMenuItem *)i { [((RailItem *)i.representedObject).app terminate]; }

- (void)togglePin:(NSMenuItem *)i
{
    RailItem *it = i.representedObject;
    if (it.pinned)
        [self unpin:it.path];
    else
        [self pin:it.path at:[_view firstUnpinned]];
}

/* The launcher: every app in the usual places, by name, in a menu at the top of the Rail. */
- (void)showLauncher
{
    [self say:nil detail:nil at:0];
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Apps"];
    NSMutableDictionary<NSString *, NSString *> *apps = [NSMutableDictionary dictionary];
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *dir in @[ @"/Applications", @"/System/Applications", @"/System/Applications/Utilities" ])
        for (NSString *entry in [fm contentsOfDirectoryAtPath:dir error:NULL])
            if ([entry.pathExtension isEqualToString:@"app"]) {
                NSString *path = [dir stringByAppendingPathComponent:entry];
                NSString *name = [fm displayNameAtPath:path];
                if (!apps[name])
                    apps[name] = path;
            }
    for (NSString *name in [apps.allKeys sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)]) {
        NSMenuItem *item = [menu addItemWithTitle:name action:@selector(launch:) keyEquivalent:@""];
        item.target = self;
        item.representedObject = apps[name];
        NSImage *icon = [[NSWorkspace sharedWorkspace] iconForFile:apps[name]];
        icon.size = NSMakeSize(16, 16);
        item.image = icon;
    }
    /* (at the top: the Rail's view is flipped) */
    [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(kWidth, 8) inView:_view];
}

- (void)launch:(NSMenuItem *)item
{
    [[NSWorkspace sharedWorkspace] openApplicationAtURL:[NSURL fileURLWithPath:item.representedObject]
                                          configuration:[NSWorkspaceOpenConfiguration configuration]
                                      completionHandler:nil];
}

@end

int
main(int argc, const char **argv)
{
    @autoreleasepool {
        NSApplication *app = [NSApplication sharedApplication];
        [app setActivationPolicy:NSApplicationActivationPolicyAccessory];
        RailController *c = [RailController new];
        [app setDelegate:c];
        [app run];
    }
    return 0;
}
