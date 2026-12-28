/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What AppKit itself puts in an app's menus about its windows, as on macOS: in the Window menu a list of them,
 * by title; and once the app has a window that can be a tab, the tabs' commands there, Show Tab Bar at the
 * top of the View menu (in the Window menu without one), and Close Window and Close Other Tabs beside the
 * app's Close while the key window has tabs. A command the app has already isn't added again.
 * They are there when a menu opens and when a key is looked for. macOS has Show All Tabs too, which waits for the overview.
 */
#import "AppKit_Finch.h"

static NSString *const window_id = @"_FinchWindowsMenuItem", *const tab_id = @"_FinchTabMenuItem", *const close_id = @"_FinchCloseTabMenuItem";
static char title_key, taken_out_key; /* what addWindowsItem: and removeWindowsItem: said of a window */
static BOOL has_tabs; /* a window that can be a tab has been shown */

@interface NSWindow (FinchCloseTabs)
- (void)performCloseTabbedWindowGroup:(id)sender;
- (void)performCloseOtherTabs:(id)sender;
@end

#pragma mark - The list of windows

static NSString *
listed_title(NSWindow *w)
{
    return objc_getAssociatedObject(w, &title_key) ?: [w title];
}

static NSArray<NSWindow *> *
listed_windows(void)
{
    NSMutableArray *all = [NSMutableArray array];
    for (NSWindow *w in [NSApp windows]) {
        if (objc_getAssociatedObject(w, &taken_out_key))
            continue;
        if (!objc_getAssociatedObject(w, &title_key)) {
            if ([w isExcludedFromWindowsMenu] || ![[w title] length] || !([w styleMask] & NSWindowStyleMaskTitled) || [w isKindOfClass:[NSPanel class]])
                continue;
            BOOL shown = [w isVisible] || [w isMiniaturized];
            for (NSWindow *tab in [w tabbedWindows]) /* (one tab is on screen for all) */
                shown = shown || [tab isVisible] || [tab isMiniaturized];
            if (!shown)
                continue;
        }
        [all addObject:w];
    }
    [all sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(NSWindow *a, NSWindow *b) {
        return [listed_title(a) localizedStandardCompare:listed_title(b)];
    }];
    return all;
}

static void
update_list(NSMenu *menu)
{
    NSArray<NSWindow *> *windows = listed_windows();
    NSMutableArray<NSMenuItem *> *is = [NSMutableArray array];
    for (NSMenuItem *i in [menu itemArray])
        if ([[i identifier] isEqualToString:window_id])
            [is addObject:i];
    NSUInteger want = [windows count] ? [windows count] + 1 : 0;
    /* (always at the end, after what the app may have added since) */
    if ([is count] != want || (want && [menu indexOfItem:[is objectAtIndex:0]] != [menu numberOfItems] - (NSInteger)want)) {
        for (NSMenuItem *i in is)
            [menu removeItem:i];
        [is removeAllObjects];
        for (NSUInteger k = 0; k < want; k++) {
            NSMenuItem *i = k ? [[[NSMenuItem alloc] initWithTitle:@"" action:@selector(makeKeyAndOrderFront:) keyEquivalent:@""] autorelease] : [NSMenuItem separatorItem];
            [i setIdentifier:window_id];
            [menu addItem:i];
            [is addObject:i];
        }
    }
    for (NSUInteger k = 1; k < want; k++) {
        NSWindow *w = [windows objectAtIndex:k - 1];
        NSMenuItem *i = [is objectAtIndex:k];
        NSString *title = listed_title(w);
        if (![[i title] isEqualToString:title])
            [i setTitle:title];
        if ([i target] != w)
            [i setTarget:w];
        NSControlStateValue state = [w isKeyWindow] || [w isMainWindow] ? NSControlStateValueOn : NSControlStateValueOff;
        if ([i state] != state)
            [i setState:state];
    }
}

/* The windows are others now, or have other names: the menu says so soon. */
void
FinchWindowsMenuChanged(void)
{
    static BOOL soon;
    if (soon || ![NSApp windowsMenu] || ![NSThread isMainThread])
        return;
    soon = YES;
    CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopCommonModes, ^{
        soon = NO;
        if ([NSApp windowsMenu])
            update_list([NSApp windowsMenu]);
    });
}

@implementation NSApplication (FinchWindowsMenu)

- (void)addWindowsItem:(NSWindow *)win title:(NSString *)string filename:(BOOL)isFilename
{
    if (!win)
        return;
    objc_setAssociatedObject(win, &taken_out_key, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(win, &title_key, isFilename ? [string lastPathComponent] : string, OBJC_ASSOCIATION_COPY_NONATOMIC);
    if ([self windowsMenu])
        update_list([self windowsMenu]);
}

- (void)changeWindowsItem:(NSWindow *)win title:(NSString *)string filename:(BOOL)isFilename { [self addWindowsItem:win title:string filename:isFilename]; }

- (void)removeWindowsItem:(NSWindow *)win
{
    if (!win)
        return;
    objc_setAssociatedObject(win, &title_key, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(win, &taken_out_key, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if ([self windowsMenu])
        update_list([self windowsMenu]);
}

- (void)updateWindowsItem:(NSWindow *)win
{
    if (win)
        objc_setAssociatedObject(win, &taken_out_key, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if ([self windowsMenu])
        update_list([self windowsMenu]);
}

@end

/* A title the window is given counts again; one that is closed is forgotten. */
void
FinchWindowsMenuForget(NSWindow *window)
{
    objc_setAssociatedObject(window, &title_key, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    FinchWindowsMenuChanged();
}

#pragma mark - Tabs

static NSMenuItem *
item_for(NSMenu *menu, SEL action, NSString *not_id)
{
    for (NSMenuItem *i in [menu itemArray]) {
        if ([i action] == action && ![[i identifier] isEqualToString:not_id])
            return i;
        NSMenuItem *in = [i submenu] ? item_for([i submenu], action, not_id) : nil;
        if (in)
            return in;
    }
    return nil;
}

static NSMenu *
view_menu(void)
{
    NSString *local = [[NSBundle bundleForClass:[NSWindow class]] localizedStringForKey:@"View" value:@"View" table:nil];
    for (NSMenuItem *i in [[NSApp mainMenu] itemArray]) {
        NSString *t = [[i submenu] title];
        if ([t isEqualToString:@"View"] || [t isEqualToString:local])
            return [i submenu];
    }
    return nil;
}

static NSInteger
add(NSMenu *menu, NSInteger at, NSString *title, SEL action, NSString *key, NSEventModifierFlags flags)
{
    if (action && item_for([NSApp mainMenu], action, nil))
        return at;
    NSMenuItem *i = action ? [[[NSMenuItem alloc] initWithTitle:title action:action keyEquivalent:key] autorelease] : [NSMenuItem separatorItem];
    if (action)
        [i setKeyEquivalentModifierMask:flags];
    [i setIdentifier:tab_id];
    [menu insertItem:i atIndex:at];
    return at + 1;
}

static void
add_tab_items(void)
{
    static __weak NSMenu *did_windows, *did_view;
    NSMenu *windows = [NSApp windowsMenu], *view = view_menu();
    if (view && did_view != view) {
        did_view = view;
        NSInteger n = add(view, 0, @"Show Tab Bar", @selector(toggleTabBar:), @"", NSEventModifierFlagCommand);
        if (n && n < [view numberOfItems])
            add(view, n, nil, NULL, nil, 0);
    }
    if (!windows || did_windows == windows)
        return;
    did_windows = windows;
    NSInteger at = [windows numberOfItems]; /* before the windows */
    while (at > 0 && [[[windows itemAtIndex:at - 1] identifier] isEqualToString:window_id])
        at--;
    NSInteger first = at;
    at = add(windows, at, @"Show Previous Tab", @selector(selectPreviousTab:), @"\t", NSEventModifierFlagControl | NSEventModifierFlagShift);
    at = add(windows, at, @"Show Next Tab", @selector(selectNextTab:), @"\t", NSEventModifierFlagControl);
    at = add(windows, at, @"Move Tab to New Window", @selector(moveTabToNewWindow:), @"", NSEventModifierFlagCommand);
    at = add(windows, at, @"Merge All Windows", @selector(mergeAllWindows:), @"", NSEventModifierFlagCommand);
    if (!view)
        at = add(windows, at, @"Show Tab Bar", @selector(toggleTabBar:), @"", NSEventModifierFlagCommand);
    if (at > first && first > 0 && ![[windows itemAtIndex:first - 1] isSeparatorItem])
        add(windows, first, nil, NULL, nil, 0);
}

/* Close closes a tab when there are several; closing them all is another command then. */
static void
update_close(void)
{
    static BOOL renamed;
    NSMenuItem *close = item_for([NSApp mainMenu], @selector(performClose:), nil);
    NSMenu *menu = [close menu];
    if (!menu)
        return;
    BOOL tabs = [[[NSApp keyWindow] tabbedWindows] count] > 1;
    NSMutableArray *mine = [NSMutableArray array];
    for (NSMenuItem *i in [menu itemArray])
        if ([[i identifier] isEqualToString:close_id])
            [mine addObject:i];
    if (tabs == ([mine count] != 0) && (tabs || !renamed))
        return;
    for (NSMenuItem *i in mine)
        [menu removeItem:i];
    if (!tabs) {
        [close setTitle:@"Close Window"];
        renamed = NO;
        return;
    }
    renamed = YES;
    [close setTitle:@"Close Tab"];
    if (!item_for([NSApp mainMenu], @selector(performCloseTabbedWindowGroup:), nil)) {
        NSMenuItem *i = [[[NSMenuItem alloc] initWithTitle:@"Close Window" action:@selector(performCloseTabbedWindowGroup:) keyEquivalent:@"W"] autorelease];
        [i setKeyEquivalentModifierMask:NSEventModifierFlagCommand | NSEventModifierFlagShift];
        [i setIdentifier:close_id];
        [menu insertItem:i atIndex:[menu indexOfItem:close]];
    }
    if (!item_for([NSApp mainMenu], @selector(performCloseOtherTabs:), nil)) {
        NSMenuItem *i = [[[NSMenuItem alloc] initWithTitle:@"Close Other Tabs" action:@selector(performCloseOtherTabs:) keyEquivalent:[close keyEquivalent]] autorelease];
        [i setKeyEquivalentModifierMask:[close keyEquivalentModifierMask] | NSEventModifierFlagOption];
        [i setIdentifier:close_id];
        [i setAlternate:YES];
        [menu insertItem:i atIndex:[menu indexOfItem:close] + 1];
    }
}

void
FinchWindowsMenuHasTabs(void)
{
    has_tabs = YES;
}

/* Before a menu opens (nil: before a key is looked for in all of them). */
void
FinchWindowsMenuPrepare(NSMenu *menu)
{
    if (!NSApp)
        return;
    NSMenu *windows = [NSApp windowsMenu];
    if (has_tabs && [NSWindow allowsAutomaticWindowTabbing] && [NSApp mainMenu]) {
        if (!menu || menu == windows || menu == view_menu())
            add_tab_items();
        if (!menu || menu == [item_for([NSApp mainMenu], @selector(performClose:), nil) menu])
            update_close();
    }
    if (windows && menu == windows)
        update_list(windows);
}

@implementation NSWindow (FinchCloseTabs)

- (void)performCloseTabbedWindowGroup:(id)sender
{
    NSArray *tabs = [[[self tabbedWindows] retain] autorelease] ?: @[ self ];
    /* the one that is shown last, so that it doesn't show each of the others on the way */
    for (NSWindow *w in tabs)
        if (w != self)
            [w performClose:sender];
    [self performClose:sender];
}

- (void)performCloseOtherTabs:(id)sender
{
    for (NSWindow *w in [[[self tabbedWindows] retain] autorelease])
        if (w != self)
            [w performClose:sender];
}

/* Whether a tab command can be chosen, or -1 for any other. Show Tab Bar says what it would do. */
- (int)_finchValidatesTabItem:(id<NSValidatedUserInterfaceItem>)item
{
    SEL a = [item action];
    NSUInteger tabs = [[self tabbedWindows] count];
    if (a == @selector(selectNextTab:) || a == @selector(selectPreviousTab:) || a == @selector(moveTabToNewWindow:) || a == @selector(performCloseOtherTabs:))
        return tabs > 1;
    if (a == @selector(performCloseTabbedWindowGroup:))
        return ([self styleMask] & NSWindowStyleMaskClosable) != 0;
    if (a == @selector(toggleTabBar:)) {
        if ([(id)item isKindOfClass:[NSMenuItem class]])
            [(NSMenuItem *)item setTitle:[[self tabGroup] isTabBarVisible] ? @"Hide Tab Bar" : @"Show Tab Bar"];
        return tabs < 2 && ([self styleMask] & NSWindowStyleMaskTitled) && [self tabbingMode] != NSWindowTabbingModeDisallowed;
    }
    if (a == @selector(mergeAllWindows:)) {
        for (NSWindow *w in [NSApp windows])
            if (FinchWindowCanJoin(w, self))
                return YES;
        return NO;
    }
    return -1;
}

@end
