/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Window tabs (NSWindowTabGroup, NSWindowTab and NSWindow's tabbing calls). A window is in
 * a group of its own until another is added to it as a tab. The windows of a group share
 * one frame and only the selected one is on screen, as on macOS. Each has the group's tabs in
 * a row under its title bar (FinchTabBar), which the Window menu's commands (Show Next Tab, ...)
 * switch as well. Closing a tab selects the one beside it.
 */
#import "AppKit_Finch.h"
#import "FinchTheme.h"

@interface NSWindowTabGroup ()
- (instancetype)_finchInitWithIdentifier:(NSWindowTabbingIdentifier)identifier;
- (void)_finchToggleBar;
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

static char group_key, tab_key, identifier_key, bar_key, stale_key;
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
        [window orderWindow:NSWindowAbove relativeTo:[previous windowNumber]];
        [previous orderOut:nil];
        if ([previous isKeyWindow])
            [window makeKeyWindow];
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
    [window setFrame:[self frame] display:NO];
    if ([self isVisible]) {
        [g setSelectedWindow:self];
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
    [self setFrame:NSOffsetRect(frame, 24, -24) display:NO];
    [self makeKeyAndOrderFront:nil];
}

- (IBAction)mergeAllWindows:(id)sender
{
    for (NSWindow *w in [NSApp windows])
        if (w != self && [w isVisible] && [[w tabbingIdentifier] isEqualToString:[self tabbingIdentifier]] &&
            [w tabbingMode] != NSWindowTabbingModeDisallowed)
            [self addTabbedWindow:w ordered:NSWindowAbove];
    [[self tabGroup] setSelectedWindow:self];
}

- (IBAction)toggleTabBar:(id)sender { [[self tabGroup] _finchToggleBar]; }
- (IBAction)toggleTabOverview:(id)sender
{
    [[self tabGroup] setOverviewVisible:![[self tabGroup] isOverviewVisible]];
}

@end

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
    if (objc_getAssociatedObject(window, &stale_key)) {
        objc_setAssociatedObject(window, &stale_key, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [window _finchTabBarChanged];
    }
    NSWindowTabGroup *g = objc_getAssociatedObject(window, &group_key);
    if (g && [g selectedWindow] != window)
        [g setSelectedWindow:window];
}

#pragma mark - The tabs' row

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
    NSMutableArray *tabs = [NSMutableArray array];
    for (NSView *v in [self subviews])
        if ([v isKindOfClass:[FinchTabButton class]])
            [tabs addObject:v];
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
    NSRect b = [self bounds];
    NSUInteger n = 0;
    for (NSView *v in [self subviews])
        n += [v isKindOfClass:[FinchTabButton class]];
    CGFloat room = NSWidth(b) - (_more ? MORE : 0), x = 0;
    CGFloat w = n ? MAX((CGFloat)NARROWEST, MIN((CGFloat)WIDEST, floor(room / n))) : 0;
    for (NSView *v in [self subviews])
        if ([v isKindOfClass:[FinchTabButton class]]) {
            [v setFrame:NSMakeRect(x, 0, w, NSHeight(b))];
            x += w;
        }
    [_more setFrame:NSMakeRect(MIN(x, room) + 4, 4, MORE - 8, NSHeight(b) - 8)];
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
