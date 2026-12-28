/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Window tabs (NSWindowTabGroup, NSWindowTab and NSWindow's tabbing calls). A window is in
 * a group of its own until another is added to it as a tab. The windows of a group share
 * one frame and only the selected one is on screen, as on macOS. Each has the group's tabs in
 * a row under its title bar (FinchTabBar), which the Window menu's commands (Show Next Tab, ...)
 * switch as well. Closing a tab selects the one beside it. A tab is dragged along its row, out of it
 * into a window of its own, and into another window's row.
 */
#import "AppKit_Finch.h"
#import "FinchTheme.h"

@interface NSWindowTabGroup ()
- (instancetype)_finchInitWithIdentifier:(NSWindowTabbingIdentifier)identifier;
- (void)_finchToggleBar;
- (void)_finchMove:(NSWindow *)window toIndex:(NSUInteger)i;
@end

@implementation NSWindowTab {
    __weak NSWindow *_window;
    NSString *_title, *_toolTip;
    NSAttributedString *_attributedTitle;
    NSView *_accessoryView;
}

- (instancetype)_finchInitWithWindow:(NSWindow *)window
{
    if ((self = [super init]))
        _window = window;
    return self;
}

- (void)dealloc
{
    [_title release];
    [_toolTip release];
    [_attributedTitle release];
    [_accessoryView release];
    [super dealloc];
}

- (NSString *)title { return _title ?: [_window title] ?: @""; }
- (void)setTitle:(NSString *)title
{
    [_title autorelease];
    _title = [title copy];
    FinchWindowTabTitleChanged(_window);
}
- (NSAttributedString *)attributedTitle { return _attributedTitle; }
- (void)setAttributedTitle:(NSAttributedString *)title
{
    [_attributedTitle autorelease];
    _attributedTitle = [title copy];
}
- (NSString *)toolTip { return _toolTip ?: [self title]; }
- (void)setToolTip:(NSString *)tip
{
    [_toolTip autorelease];
    _toolTip = [tip copy];
}
- (NSWindow *)window { return _window; }
- (NSImage *)image { return nil; } /* tabs show no icon on Finch yet (private) */
- (void)setImage:(NSImage *)image {}
- (NSView *)accessoryView { return _accessoryView; }
- (void)setAccessoryView:(NSView *)view
{
    [_accessoryView autorelease];
    _accessoryView = [view retain];
}

@end

static char group_key, tab_key, identifier_key, bar_key, stale_key, shown_key;
static void tabs_changed(NSArray<NSWindow *> *windows);

@implementation NSWindowTabGroup {
    NSString *_identifier;
    NSMutableArray<NSWindow *> *_windows; /* not retained: windows own their groups */
    __weak NSWindow *_selected;
    BOOL _overviewVisible, _barShown;
}

- (instancetype)_finchInitWithIdentifier:(NSWindowTabbingIdentifier)identifier
{
    if ((self = [super init])) {
        _identifier = [identifier copy];
        _windows = (NSMutableArray *)CFArrayCreateMutable(NULL, 0, NULL);
    }
    return self;
}

- (void)dealloc
{
    [_identifier release];
    [_windows release];
    [super dealloc];
}

- (NSWindowTabbingIdentifier)identifier { return _identifier; }
- (NSArray<NSWindow *> *)windows { return [[_windows copy] autorelease]; }
- (BOOL)isOverviewVisible { return _overviewVisible; }
- (void)setOverviewVisible:(BOOL)visible { _overviewVisible = visible; }
- (BOOL)isTabBarVisible { return [_windows count] > 1 || (_barShown && [_windows count]); }
/* (by the user, for a window without other tabs) */
- (void)_finchToggleBar
{
    _barShown = !_barShown;
    tabs_changed(_windows);
}
- (NSWindow *)selectedWindow { return _selected; }

- (void)_finchMove:(NSWindow *)window toIndex:(NSUInteger)i
{
    NSUInteger was = [_windows indexOfObject:window];
    if (was == NSNotFound || was == i || i >= [_windows count])
        return;
    [_windows removeObjectAtIndex:was];
    [_windows insertObject:window atIndex:i];
    tabs_changed(_windows);
}

/* Shows the selected window where the group is, and takes the others off screen. */
- (void)setSelectedWindow:(NSWindow *)window
{
    if (!window || ![_windows containsObject:window])
        return;
    NSWindow *previous = _selected;
    _selected = window;
    if (previous != window)
        tabs_changed(_windows);
    if (previous && previous != window && [previous isVisible]) {
        [window setFrame:[previous frame] display:NO];
        BOOL key = [previous isKeyWindow]; /* (which goes over first: else another window gets it as this one goes) */
        [window orderWindow:NSWindowAbove relativeTo:[previous windowNumber]];
        if (key)
            [window makeKeyWindow];
        [previous orderOut:nil];
    }
}

- (void)_finchAttach:(NSWindow *)window
{
    NSWindowTabGroup *old = objc_getAssociatedObject(window, &group_key);
    if (old && old != self)
        [old removeWindow:window];
    objc_setAssociatedObject(window, &group_key, self, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

- (void)insertWindow:(NSWindow *)window atIndex:(NSInteger)index
{
    if (!window || [_windows containsObject:window])
        return;
    [self _finchAttach:window];
    [_windows insertObject:window atIndex:(NSUInteger)MAX(0, MIN(index, (NSInteger)[_windows count]))];
    if (!_selected)
        _selected = window;
    if ([_windows count] > 1)
        tabs_changed(_windows);
}

- (void)addWindow:(NSWindow *)window
{
    [self insertWindow:window atIndex:(NSInteger)[_windows count]];
}

/* A window leaves the group (closed, or moved to a window of its own); the tab beside it
   is selected if it was. */
- (void)removeWindow:(NSWindow *)window
{
    NSUInteger i = [_windows indexOfObject:window];
    if (i == NSNotFound)
        return;
    BOOL wasSelected = _selected == window;
    BOOL wasOnScreen = [window isVisible];
    [_windows removeObjectAtIndex:i];
    if (objc_getAssociatedObject(window, &group_key) == self)
        objc_setAssociatedObject(window, &group_key, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (wasSelected) {
        _selected = nil;
        if ([_windows count]) {
            NSWindow *next = [_windows objectAtIndex:MIN(i, [_windows count] - 1)];
            _selected = next;
            if (wasOnScreen) {
                [next setFrame:[window frame] display:NO];
                [next makeKeyAndOrderFront:nil];
            }
        }
    }
    tabs_changed([_windows arrayByAddingObject:window]);
}

@end

@implementation NSWindow (FinchTabbing)

- (NSWindowTabGroup *)tabGroup
{
    NSWindowTabGroup *g = objc_getAssociatedObject(self, &group_key);
    if (!g) {
        g = [[[NSWindowTabGroup alloc] _finchInitWithIdentifier:[self tabbingIdentifier]] autorelease];
        [g addWindow:self];
    }
    return g;
}

- (NSWindowTab *)tab
{
    NSWindowTab *t = objc_getAssociatedObject(self, &tab_key);
    if (!t) {
        t = [[[NSWindowTab alloc] _finchInitWithWindow:self] autorelease];
        objc_setAssociatedObject(self, &tab_key, t, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return t;
}

/* Unless set, Apple's form: the class, its controller's and delegate's, and "VT". */
- (NSWindowTabbingIdentifier)tabbingIdentifier
{
    NSString *set = objc_getAssociatedObject(self, &identifier_key);
    if (set)
        return set;
    return [NSString stringWithFormat:@"%@-%@-%@-VT-", [self className],
                                      [self windowController] ? NSStringFromClass([[self windowController] class]) : @"(null)",
                                      [self delegate] ? NSStringFromClass([(id)[self delegate] class]) : @"(null)"];
}

- (void)setTabbingIdentifier:(NSWindowTabbingIdentifier)identifier
{
    objc_setAssociatedObject(self, &identifier_key, identifier, OBJC_ASSOCIATION_COPY_NONATOMIC);
}

- (NSArray<NSWindow *> *)tabbedWindows
{
    NSWindowTabGroup *g = objc_getAssociatedObject(self, &group_key);
    return [[g windows] count] > 1 ? [g windows] : nil;
}

/* The new tab goes beside this one (after it for NSWindowAbove) and is selected. */
- (void)addTabbedWindow:(NSWindow *)window ordered:(NSWindowOrderingMode)ordered
{
    if (!window || window == self)
        return;
    NSWindowTabGroup *g = [self tabGroup];
    NSUInteger at = [[g windows] indexOfObject:self];
    [g insertWindow:window atIndex:(NSInteger)(ordered == NSWindowBelow ? at : at + 1)];
    NSWindow *shown = [self isVisible] ? self : [g selectedWindow]; /* (this one may be behind another tab) */
    [window setFrame:[shown frame] display:NO];
    if ([shown isVisible]) {
        [g setSelectedWindow:shown];
        [g setSelectedWindow:window];
    }
}

- (void)_finchSelectTabBy:(NSInteger)step
{
    NSArray *ws = [[self tabGroup] windows];
    NSUInteger n = [ws count], i = [ws indexOfObject:[[self tabGroup] selectedWindow] ?: self];
    if (n < 2 || i == NSNotFound)
        return;
    [[self tabGroup] setSelectedWindow:[ws objectAtIndex:(i + n + (NSUInteger)step) % n]];
}

- (IBAction)selectNextTab:(id)sender { [self _finchSelectTabBy:1]; }
- (IBAction)selectPreviousTab:(id)sender { [self _finchSelectTabBy:-1]; }

- (IBAction)moveTabToNewWindow:(id)sender
{
    NSWindowTabGroup *g = objc_getAssociatedObject(self, &group_key);
    if ([[g windows] count] < 2)
        return;
    NSRect frame = [self frame];
    [g removeWindow:self];
    [self setFrame:NSOffsetRect(frame, 29, -29) display:NO];
    [self makeKeyAndOrderFront:nil];
}

- (IBAction)mergeAllWindows:(id)sender
{
    for (NSWindow *w in [NSApp windows])
        if (FinchWindowCanJoin(w, self))
            for (NSWindow *tab in [w tabbedWindows] ?: @[ w ]) /* (each at the end, in their order) */
                [[[self tabGroup] windows].lastObject addTabbedWindow:tab ordered:NSWindowAbove];
    [[self tabGroup] setSelectedWindow:self];
}

- (IBAction)toggleTabBar:(id)sender { [[self tabGroup] _finchToggleBar]; }
- (IBAction)toggleTabOverview:(id)sender
{
    [[self tabGroup] setOverviewVisible:![[self tabGroup] isOverviewVisible]];
}

@end

/* Whether a window has, or could have, a row of tabs. */
static BOOL
can_be_tab(NSWindow *w)
{
    return ([w styleMask] & NSWindowStyleMaskTitled) && [w tabbingMode] != NSWindowTabbingModeDisallowed && ![w isKindOfClass:[NSPanel class]] && ![w isSheet];
}

BOOL
FinchWindowCanJoin(NSWindow *w, NSWindow *other)
{
    return w != other && [w isVisible] && can_be_tab(w) && can_be_tab(other) && [[w tabbingIdentifier] isEqualToString:[other tabbingIdentifier]] &&
           ![[[other tabGroup] windows] containsObject:w];
}

/* A window that shows for the first time becomes a tab of one of its kind, if it or the user prefers that. */
static void
tab_automatically(NSWindow *window)
{
    if (objc_getAssociatedObject(window, &shown_key))
        return;
    objc_setAssociatedObject(window, &shown_key, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (!can_be_tab(window))
        return;
    FinchWindowsMenuHasTabs();
    if (![NSWindow allowsAutomaticWindowTabbing] || [[window tabbedWindows] count] > 1)
        return;
    NSWindow *host = nil;
    for (NSWindow *w in [@[ [NSApp mainWindow] ?: window ] arrayByAddingObjectsFromArray:[NSApp orderedWindows]])
        if (w != window && [w isVisible] && can_be_tab(w) && [[w tabbingIdentifier] isEqualToString:[window tabbingIdentifier]]) {
            host = w;
            break;
        }
    NSWindowUserTabbingPreference user = [NSWindow userTabbingPreference];
    if (host && ([window tabbingMode] == NSWindowTabbingModePreferred || user == NSWindowUserTabbingPreferenceAlways ||
                 (user == NSWindowUserTabbingPreferenceInFullScreen && ([host styleMask] & NSWindowStyleMaskFullScreen))))
        [host addTabbedWindow:window ordered:NSWindowAbove];
}

void
FinchWindowTabWillClose(NSWindow *window)
{
    NSView *bar = objc_getAssociatedObject(window, &bar_key);
    if (bar) {
        /* nothing in it is laid out any more: its controller and delegates may be gone. If it's shown again it is then */
        [bar removeFromSuperview];
        objc_setAssociatedObject(window, &bar_key, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(window, &stale_key, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    [(NSWindowTabGroup *)objc_getAssociatedObject(window, &group_key) removeWindow:window];
}

/* A tab that is ordered in comes instead of the one that is shown. */
void
FinchWindowTabWillOrderIn(NSWindow *window)
{
    tab_automatically(window);
    if (objc_getAssociatedObject(window, &stale_key)) {
        objc_setAssociatedObject(window, &stale_key, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [window _finchTabBarChanged];
    }
    NSWindowTabGroup *g = objc_getAssociatedObject(window, &group_key);
    if (g && [g selectedWindow] != window)
        [g setSelectedWindow:window];
}

#pragma mark - The tabs' row

static void drag_tab(NSWindow *tab, NSEvent *down, CGFloat hold);

/* One tab: its window's title, and a button that closes it, seen on the selected tab and under the mouse. */
@interface FinchTabButton : NSView
@end

@implementation FinchTabButton {
@public
    __weak NSWindow *_tab;
    BOOL _selected, _over, _overClose, _pressing;
}

enum { CLOSE = 16, INSET = 8 };

- (NSRect)closeRect { return NSMakeRect(INSET - 2, floor((NSHeight([self bounds]) - CLOSE) / 2), CLOSE, CLOSE); }
- (BOOL)closable { return ([_tab styleMask] & NSWindowStyleMaskClosable) != 0; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
- (BOOL)mouseDownCanMoveWindow { return NO; }

- (void)updateTrackingAreas
{
    [super updateTrackingAreas];
    for (NSTrackingArea *a in [self trackingAreas])
        [self removeTrackingArea:a];
    NSTrackingArea *a = [[NSTrackingArea alloc] initWithRect:NSZeroRect
                                                     options:NSTrackingMouseEnteredAndExited | NSTrackingMouseMoved | NSTrackingActiveInActiveApp | NSTrackingInVisibleRect
                                                       owner:self userInfo:nil];
    [self addTrackingArea:a];
    [a release];
}

- (void)mouseAt:(NSEvent *)e over:(BOOL)over
{
    BOOL close = over && NSPointInRect([self convertPoint:[e locationInWindow] fromView:nil], [self closeRect]);
    if (over == _over && close == _overClose)
        return;
    _over = over;
    _overClose = close;
    [self setNeedsDisplay:YES];
}
- (void)mouseEntered:(NSEvent *)e { [self mouseAt:e over:YES]; }
- (void)mouseMoved:(NSEvent *)e { [self mouseAt:e over:YES]; }
- (void)mouseExited:(NSEvent *)e { [self mouseAt:e over:NO]; }

- (void)drawRect:(NSRect)dirty
{
    NSRect b = [self bounds];
    BOOL key = [[self window] isKeyWindow];
    if (_selected) {
        /* a card that joins what is below it, with the accent on its top edge */
        [[NSColor windowBackgroundColor] set];
        NSRectFill(b);
        [[NSColor separatorColor] set];
        NSRectFillUsingOperation(NSMakeRect(0, 0, 1, NSHeight(b)), NSCompositingOperationSourceOver);
        NSRectFillUsingOperation(NSMakeRect(NSMaxX(b) - 1, 0, 1, NSHeight(b)), NSCompositingOperationSourceOver);
        [key ? [NSColor controlAccentColor] : [NSColor separatorColor] set];
        NSRectFillUsingOperation(NSMakeRect(0, NSMaxY(b) - 2, NSWidth(b), 2), NSCompositingOperationSourceOver);
    } else {
        if (_over) {
            [[[NSColor labelColor] colorWithAlphaComponent:0.06] set];
            NSRectFillUsingOperation(NSMakeRect(0, 1, NSWidth(b), NSHeight(b) - 1), NSCompositingOperationSourceOver);
        }
        [[NSColor separatorColor] set];
        NSRectFillUsingOperation(NSMakeRect(0, 0, NSWidth(b), 1), NSCompositingOperationSourceOver);
        NSRectFillUsingOperation(NSMakeRect(NSMaxX(b) - 1, 7, 1, NSHeight(b) - 14), NSCompositingOperationSourceOver);
    }
    NSRect c = [self closeRect];
    if ([self closable] && (_selected || _over)) {
        if (_overClose) {
            [[[NSColor labelColor] colorWithAlphaComponent:_pressing ? 0.24 : 0.12] set];
            [[NSBezierPath bezierPathWithRoundedRect:c xRadius:3 yRadius:3] fill];
        }
        NSBezierPath *x = [NSBezierPath bezierPath];
        NSPoint m = NSMakePoint(NSMidX(c), NSMidY(c));
        [x moveToPoint:NSMakePoint(m.x - 3, m.y - 3)];
        [x lineToPoint:NSMakePoint(m.x + 3, m.y + 3)];
        [x moveToPoint:NSMakePoint(m.x - 3, m.y + 3)];
        [x lineToPoint:NSMakePoint(m.x + 3, m.y - 3)];
        [x setLineWidth:1.25];
        [_overClose || _selected ? [NSColor labelColor] : [NSColor secondaryLabelColor] set];
        [x stroke];
    }
    NSMutableParagraphStyle *style = [[NSMutableParagraphStyle new] autorelease];
    [style setAlignment:NSTextAlignmentCenter];
    [style setLineBreakMode:NSLineBreakByTruncatingTail];
    NSFont *font = [NSFont systemFontOfSize:11 weight:_selected ? NSFontWeightMedium : NSFontWeightRegular];
    NSAttributedString *t = [[_tab tab] attributedTitle];
    if (!t)
        t = [[[NSAttributedString alloc] initWithString:[[_tab tab] title]
                                             attributes:@{NSFontAttributeName : font, NSParagraphStyleAttributeName : style,
                                                          NSForegroundColorAttributeName : _selected && key ? [NSColor labelColor] : [NSColor secondaryLabelColor]}]
            autorelease];
    CGFloat h = ceil([t size].height), side = INSET + CLOSE + 2;
    [t drawInRect:NSMakeRect(side, floor((NSHeight(b) - h) / 2), MAX(0, NSWidth(b) - 2 * side), h)];
}

- (void)mouseDown:(NSEvent *)event
{
    NSWindow *here = [self window], *tab = [[_tab retain] autorelease];
    [[self retain] autorelease];
    if (![self closable] || !NSPointInRect([self convertPoint:[event locationInWindow] fromView:nil], [self closeRect])) {
        [self accessibilityPerformPress];
        [tab makeKeyWindow];
        drag_tab(tab, event, [self convertPoint:[event locationInWindow] fromView:nil].x);
        return;
    }
    BOOL inside = _overClose = _pressing = YES;
    [self setNeedsDisplay:YES];
    [here displayIfNeeded];
    NSEvent *e;
    while ((e = [here nextEventMatchingMask:NSEventMaskLeftMouseUp | NSEventMaskLeftMouseDragged])) {
        inside = NSPointInRect([self convertPoint:[e locationInWindow] fromView:nil], [self closeRect]);
        if ([e type] == NSEventTypeLeftMouseUp)
            break;
    }
    _pressing = NO;
    [self setNeedsDisplay:YES];
    if (inside)
        [tab performClose:self];
}

- (NSMenu *)menuForEvent:(NSEvent *)e
{
    NSMenu *m = [[[NSMenu alloc] initWithTitle:@""] autorelease];
    [[m addItemWithTitle:@"Close Tab" action:@selector(performClose:) keyEquivalent:@""] setTarget:_tab];
    [[m addItemWithTitle:@"Close Other Tabs" action:@selector(performCloseOtherTabs:) keyEquivalent:@""] setTarget:_tab];
    [[m addItemWithTitle:@"Move Tab to New Window" action:@selector(moveTabToNewWindow:) keyEquivalent:@""] setTarget:_tab];
    return m;
}

- (BOOL)isAccessibilityElement { return YES; }
- (NSAccessibilityRole)accessibilityRole { return NSAccessibilityRadioButtonRole; }
- (NSAccessibilitySubrole)accessibilitySubrole { return NSAccessibilityTabButtonSubrole; }
- (NSString *)accessibilityLabel { return [[_tab tab] title]; }
- (id)accessibilityValue { return @(_selected); }
- (BOOL)accessibilityPerformPress
{
    [[_tab tabGroup] setSelectedWindow:_tab];
    return YES;
}

@end

@interface FinchTabBar : NSView
@end

@implementation FinchTabBar {
    NSButton *_more;
    NSMutableArray<FinchTabButton *> *_tabs; /* in the group's order */
    __weak NSWindow *_held;                  /* the one that is being dragged, and where its left edge is */
    CGFloat _heldAt;
}

- (void)dealloc
{
    [_tabs release];
    [super dealloc];
}

enum { WIDEST = 220, NARROWEST = 48, MORE = 28 };

/* Whether anything the window's actions reach makes a new tab. */
- (id)maker
{
    NSWindow *w = [self window];
    for (id x in @[ w ?: (id)[NSNull null], [w delegate] ?: (id)[NSNull null], [w windowController] ?: (id)[NSNull null], NSApp ?: (id)[NSNull null],
                    [NSApp delegate] ?: (id)[NSNull null] ])
        if ([x respondsToSelector:@selector(newWindowForTab:)])
            return x;
    return nil;
}

- (void)more:(id)sender { [[self maker] newWindowForTab:sender]; }

- (void)showGroup:(NSWindowTabGroup *)g
{
    NSArray *ws = [g windows];
    if (!_tabs)
        _tabs = [[NSMutableArray alloc] init];
    NSMutableArray *tabs = _tabs;
    while ([tabs count] > [ws count]) {
        [[tabs lastObject] removeFromSuperview];
        [tabs removeLastObject];
    }
    while ([tabs count] < [ws count]) {
        FinchTabButton *b = [[[FinchTabButton alloc] initWithFrame:NSZeroRect] autorelease];
        [tabs addObject:b];
        [self addSubview:b];
    }
    [tabs enumerateObjectsUsingBlock:^(FinchTabButton *b, NSUInteger i, BOOL *stop) {
        b->_tab = [ws objectAtIndex:i];
        b->_selected = [g selectedWindow] == b->_tab;
        [b setToolTip:[[b->_tab tab] toolTip]];
        [b setNeedsDisplay:YES];
    }];
    if (!_more && [self maker]) {
        _more = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"plus" accessibilityDescription:@"New Tab"] target:self action:@selector(more:)];
        [_more setBordered:NO];
        [_more setToolTip:@"New Tab"];
        [_more setAccessibilityLabel:@"New Tab"];
        [self addSubview:_more];
    }
    [self setNeedsLayout:YES];
    [self setNeedsDisplay:YES];
}

- (void)setFrameSize:(NSSize)size
{
    [super setFrameSize:size];
    [self setNeedsLayout:YES];
}

- (void)layout
{
    [super layout];
    CGFloat w = [self tabWidth], x = 0, high = NSHeight([self bounds]), room = [self room];
    for (FinchTabButton *b in _tabs) {
        BOOL held = _held && b->_tab == _held;
        [b setFrame:NSMakeRect(held ? MAX(0, MIN(_heldAt, MAX(0, w * ([_tabs count] - 1)))) : x, 0, w, high)];
        x += w;
    }
    [_more setFrame:NSMakeRect(MIN(x, room) + 4, 4, MORE - 8, high - 8)];
}

- (CGFloat)room { return NSWidth([self bounds]) - (_more ? MORE : 0); }
- (CGFloat)tabWidth
{
    NSUInteger n = [_tabs count];
    return n ? MAX((CGFloat)NARROWEST, MIN((CGFloat)WIDEST, floor([self room] / n))) : 0;
}

/* Holds a tab's left edge at x while it's dragged (nil: lets go of it). It's drawn over the others. */
- (void)hold:(NSWindow *)tab at:(CGFloat)x
{
    if (tab && _held != tab)
        for (FinchTabButton *b in _tabs)
            if (b->_tab == tab)
                [self addSubview:b positioned:NSWindowAbove relativeTo:nil];
    _held = tab;
    _heldAt = x;
    [self setNeedsLayout:YES];
    [self layoutSubtreeIfNeeded];
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirty
{
    NSRect b = [self bounds];
    [FinchThemePaletteColor(@"slate") ?: [NSColor controlBackgroundColor] set];
    NSRectFill(b);
    [[[NSColor labelColor] colorWithAlphaComponent:0.05] set]; /* (a little deeper than the title bar) */
    NSRectFillUsingOperation(b, NSCompositingOperationSourceOver);
    [[NSColor separatorColor] set];
    NSRectFillUsingOperation(NSMakeRect(0, 0, NSWidth(b), 1), NSCompositingOperationSourceOver);
}

- (void)mouseDown:(NSEvent *)event { [[self superview] mouseDown:event]; }
- (BOOL)isAccessibilityElement { return YES; }
- (NSAccessibilityRole)accessibilityRole { return NSAccessibilityTabGroupRole; }
- (NSString *)accessibilityLabel { return @"Tabs"; }

@end

/* The row of a window on screen, in the screen's coordinates; empty without one. */
static NSRect
row_on_screen(NSWindow *w)
{
    FinchTabBar *bar = objc_getAssociatedObject(w, &bar_key);
    return bar && [bar window] == w ? [w convertRectToScreen:[bar convertRect:[bar bounds] toView:nil]] : NSZeroRect;
}

/* The window whose row a tab held at a point would join: the frontmost there, if it's of the same kind. */
static NSWindow *
row_at(NSPoint p, NSWindow *tab)
{
    for (NSWindow *w in [NSApp orderedWindows]) {
        if (w == tab || ![w isVisible] || [w ignoresMouseEvents] || !NSPointInRect(p, [w frame]))
            continue;
        return FinchWindowCanJoin(w, tab) && NSPointInRect(p, row_on_screen(w)) ? w : nil;
    }
    return nil;
}

/* From the press on a tab until the button is let go. In its row a tab moves among the others; pulled away from the
   row it's a window of its own, under the pointer; over another window's row it's a tab there. Escape puts it back.
   hold: how far into the tab it's held. */
static void
drag_tab(NSWindow *tab, NSEvent *down, CGFloat hold)
{
    enum { SLACK = 4, AWAY = 20 };
    [[tab retain] autorelease];
    NSWindowTabGroup *home = [[[tab tabGroup] retain] autorelease];
    NSWindow *beside = nil; /* (one of those it's with now, to put it back to) */
    NSUInteger place = [[home windows] indexOfObject:tab];
    for (NSWindow *w in [home windows])
        if (w != tab)
            beside = w;
    NSRect frame = [tab frame];
    NSPoint start = FinchEventScreenLocation(down);
    BOOL moving = NO, apart = [[tab tabbedWindows] count] < 2;
    NSPoint grip = NSMakePoint(start.x - NSMinX(frame), NSMaxY(frame) - start.y);
    for (;;) {
        NSEvent *e = [NSApp nextEventMatchingMask:NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp | NSEventMaskKeyDown
                                        untilDate:[NSDate distantFuture] inMode:NSEventTrackingRunLoopMode dequeue:YES];
        if (!e || [e type] == NSEventTypeLeftMouseUp)
            break;
        if ([e type] == NSEventTypeKeyDown) {
            if (![[e charactersIgnoringModifiers] isEqualToString:@"\x1b"])
                continue;
            [(FinchTabBar *)objc_getAssociatedObject(tab, &bar_key) hold:nil at:0];
            if (beside && ![[home windows] containsObject:tab]) {
                [beside addTabbedWindow:tab ordered:NSWindowAbove];
                [tab makeKeyWindow];
            }
            if (beside)
                [home _finchMove:tab toIndex:place];
            else
                [tab setFrameOrigin:frame.origin];
            moving = NO;
            break;
        }
        NSPoint p = FinchEventScreenLocation(e);
        if (!moving && hypot(p.x - start.x, p.y - start.y) < SLACK)
            continue;
        moving = YES;
        if (!apart) {
            NSRect row = row_on_screen(tab);
            if (NSPointInRect(p, NSInsetRect(row, -AWAY, -AWAY))) {
                FinchTabBar *bar = objc_getAssociatedObject(tab, &bar_key);
                CGFloat x = p.x - NSMinX(row) - hold, w = MAX(1, [bar tabWidth]);
                NSInteger to = (NSInteger)floor((x + w / 2) / w), n = (NSInteger)[[[tab tabGroup] windows] count];
                [[tab tabGroup] _finchMove:tab toIndex:(NSUInteger)MAX(0, MIN(to, n - 1))];
                [bar hold:tab at:x];
                continue;
            }
            [(FinchTabBar *)objc_getAssociatedObject(tab, &bar_key) hold:nil at:0];
            [[tab tabGroup] removeWindow:tab];
            apart = YES;
            /* it hangs from its title, where the pointer has it */
            grip = NSMakePoint(MIN(p.x - NSMinX(row), NSWidth(frame) - 12), 14);
            [tab setFrameOrigin:NSMakePoint(p.x - grip.x, p.y + grip.y - NSHeight([tab frame]))];
            [tab makeKeyAndOrderFront:nil];
        }
        NSWindow *into = row_at(p, tab);
        if (into) {
            FinchTabBar *bar = objc_getAssociatedObject(into, &bar_key);
            CGFloat w = MAX(1, MIN((CGFloat)WIDEST, floor([bar room] / ([[[into tabGroup] windows] count] + 1))));
            hold = w / 2;
            [[[into tabGroup] windows].lastObject addTabbedWindow:tab ordered:NSWindowAbove];
            [tab makeKeyWindow];
            CGFloat x = p.x - NSMinX(row_on_screen(tab)) - hold;
            [[tab tabGroup] _finchMove:tab toIndex:(NSUInteger)MAX(0, MIN(floor((x + hold) / w), (CGFloat)[[[tab tabGroup] windows] count] - 1))];
            [(FinchTabBar *)objc_getAssociatedObject(tab, &bar_key) hold:tab at:x];
            apart = NO;
            continue;
        }
        [tab setFrameOrigin:NSMakePoint(p.x - grip.x, p.y + grip.y - NSHeight([tab frame]))];
    }
    [(FinchTabBar *)objc_getAssociatedObject(tab, &bar_key) hold:nil at:0];
}

NSView *
FinchWindowTabBar(NSWindow *window)
{
    return objc_getAssociatedObject(window, &bar_key);
}

static void
tabs_changed(NSArray<NSWindow *> *windows)
{
    for (NSWindow *w in [[windows copy] autorelease]) {
        NSWindowTabGroup *g = objc_getAssociatedObject(w, &group_key);
        FinchTabBar *bar = objc_getAssociatedObject(w, &bar_key);
        BOOL want = [g isTabBarVisible] && ([w styleMask] & NSWindowStyleMaskTitled);
        if (want && !bar) {
            bar = [[[FinchTabBar alloc] initWithFrame:NSMakeRect(0, 0, NSWidth([w frame]), FinchTabBarHeight)] autorelease];
            objc_setAssociatedObject(w, &bar_key, bar, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            [w _finchTabBarChanged];
        } else if (!want && bar) {
            [bar removeFromSuperview];
            objc_setAssociatedObject(w, &bar_key, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            [w _finchTabBarChanged];
        }
        if (want)
            [bar showGroup:g];
    }
}

void
FinchWindowTabTitleChanged(NSWindow *window)
{
    NSWindowTabGroup *g = window ? objc_getAssociatedObject(window, &group_key) : nil;
    for (NSWindow *w in [g windows])
        [(FinchTabBar *)objc_getAssociatedObject(w, &bar_key) showGroup:g];
}
