/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Settings: its one window, its menus, and the links that open a pane. */
#import "Settings.h"

/* Whatever takes the keyboard comes into sight (macOS leaves that to the app). */
@interface SettingsWindow : NSWindow
@end
@implementation SettingsWindow
- (BOOL)makeFirstResponder:(NSResponder *)r
{
    BOOL took = [super makeFirstResponder:r];
    id v = self.firstResponder;
    if ([v isKindOfClass:[NSTextView class]] && [v isFieldEditor])
        v = [v delegate];
    if (took && [v isKindOfClass:[NSControl class]] && [v enclosingScrollView] && ![v isKindOfClass:[NSTableView class]])
        [v scrollRectToVisible:NSInsetRect([v bounds], 0, -14)];
    return took;
}
@end

@interface SettingsApp : NSObject <NSApplicationDelegate, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate>
@end

@implementation SettingsApp {
    NSArray<Pane *> *_panes;
    NSWindow *_window;
    PaneTable *_list;
    NSScrollView *_scroll;
    NSView *_foot;
    NSString *_asked;
}

static NSMenuItem *
item(NSMenu *m, NSString *title, SEL action, NSString *key, NSEventModifierFlags more)
{
    NSMenuItem *i = [m addItemWithTitle:title action:action keyEquivalent:key];
    if (key.length)
        i.keyEquivalentModifierMask = NSEventModifierFlagCommand | more;
    return i;
}

static NSMenu *
menu(NSMenu *bar, NSString *title)
{
    NSMenu *m = [[NSMenu alloc] initWithTitle:title];
    [bar addItemWithTitle:title action:nil keyEquivalent:@""].submenu = m;
    return m;
}

- (void)makeMenus
{
    NSMenu *bar = [NSMenu new], *m = menu(bar, @"Settings");
    item(m, @"About Settings", @selector(orderFrontStandardAboutPanel:), @"", 0);
    [m addItem:NSMenuItem.separatorItem];
    item(m, @"Hide Settings", @selector(hide:), @"h", 0);
    item(m, @"Hide Others", @selector(hideOtherApplications:), @"h", NSEventModifierFlagOption);
    item(m, @"Show All", @selector(unhideAllApplications:), @"", 0);
    [m addItem:NSMenuItem.separatorItem];
    item(m, @"Quit Settings", @selector(terminate:), @"q", 0);

    m = menu(bar, @"Edit");
    item(m, @"Undo", @selector(undo:), @"z", 0);
    item(m, @"Redo", @selector(redo:), @"Z", NSEventModifierFlagShift);
    [m addItem:NSMenuItem.separatorItem];
    item(m, @"Cut", @selector(cut:), @"x", 0);
    item(m, @"Copy", @selector(copy:), @"c", 0);
    item(m, @"Paste", @selector(paste:), @"v", 0);
    item(m, @"Select All", @selector(selectAll:), @"a", 0);

    m = menu(bar, @"View");
    for (NSUInteger i = 0; i < _panes.count; i++)
        item(m, _panes[i].name, @selector(showPane:), [NSString stringWithFormat:@"%lu", i + 1], 0).representedObject = _panes[i].key;

    m = menu(bar, @"Window");
    item(m, @"Close", @selector(performClose:), @"w", 0);
    item(m, @"Minimize", @selector(performMiniaturize:), @"m", 0);
    item(m, @"Zoom", @selector(performZoom:), @"", 0);
    NSApp.windowsMenu = m;
    NSApp.mainMenu = bar;
}

- (void)makeWindow
{
    enum { width = 684, height = 480, list = 172 };
    _window = [[SettingsWindow alloc] initWithContentRect:NSMakeRect(0, 0, width, height)
                                                styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable
                                                  backing:NSBackingStoreBuffered defer:NO];
    _window.releasedWhenClosed = NO;
    _window.delegate = self;
    _window.contentMinSize = NSMakeSize(620, 320);
    _window.tabbingMode = NSWindowTabbingModeDisallowed;
    NSView *all = _window.contentView;

    _list = [[PaneTable alloc] initWithFrame:NSMakeRect(0, 0, list - 4, height)];
    NSTableColumn *c = [[NSTableColumn alloc] initWithIdentifier:@"pane"];
    c.width = list - 36;
    [_list addTableColumn:c];
    _list.headerView = nil;
    _list.rowHeight = 28;
    _list.style = NSTableViewStyleSourceList;
    _list.backgroundColor = NSColor.clearColor;
    _list.allowsEmptySelection = NO;
    _list.dataSource = self;
    _list.delegate = self;
    [_list setAccessibilityLabel:@"Settings"];
    ListFrame *left = [[ListFrame alloc] initWithFrame:NSMakeRect(0, 0, list, height) list:_list back:NSColor.windowBackgroundColor border:NO];
    left.autoresizingMask = NSViewHeightSizable;
    [all addSubview:left];
    NSBox *line = [[NSBox alloc] initWithFrame:NSMakeRect(list, 0, 1, height)];
    line.boxType = NSBoxSeparator;
    line.autoresizingMask = NSViewHeightSizable;
    [all addSubview:line];

    _scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(list + 1, 0, width - list - 1, height)];
    _scroll.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    _scroll.hasVerticalScroller = YES;
    _scroll.autohidesScrollers = YES;
    _scroll.borderType = NSNoBorder;
    _scroll.backgroundColor = NSColor.controlBackgroundColor;
    [all addSubview:_scroll];
    [_window center];
    _window.frameAutosaveName = @"Settings";
    _window.initialFirstResponder = _list;
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)t { return (NSInteger)_panes.count; }
- (id)tableView:(NSTableView *)t objectValueForTableColumn:(NSTableColumn *)c row:(NSInteger)row { return _panes[(NSUInteger)row].name; }

- (NSView *)tableView:(NSTableView *)t viewForTableColumn:(NSTableColumn *)c row:(NSInteger)row
{
    Pane *p = _panes[(NSUInteger)row];
    NSTableCellView *v = [[NSTableCellView alloc] initWithFrame:NSMakeRect(0, 0, 140, 28)];
    NSImageView *i = [[NSImageView alloc] initWithFrame:NSMakeRect(4, 5, 18, 18)];
    i.image = [NSImage imageWithSystemSymbolName:p.symbol accessibilityDescription:nil];
    i.contentTintColor = NSColor.secondaryLabelColor;
    i.imageScaling = NSImageScaleProportionallyDown;
    NSTextField *f = [NSTextField labelWithString:p.name];
    f.frame = NSMakeRect(30, 5, 110, 17);
    f.autoresizingMask = NSViewWidthSizable;
    [v addSubview:i];
    [v addSubview:f];
    v.imageView = i;
    v.textField = f;
    return v;
}

- (void)tableViewSelectionDidChange:(NSNotification *)n
{
    if (_list.selectedRow >= 0)
        [self showSelected];
}

- (void)showSelected
{
    Pane *p = _panes[(NSUInteger)_list.selectedRow];
    Form *f = p.form;
    [p refresh];
    [_foot removeFromSuperview];
    _foot = p.foot;
    NSRect all = _window.contentView.bounds, room = _scroll.frame;
    room.origin.y = _foot ? NSHeight(_foot.frame) : 0;
    room.size.height = NSHeight(all) - room.origin.y;
    _scroll.frame = room;
    if (_foot) {
        _foot.frame = NSMakeRect(NSMinX(room), 0, NSWidth(room), room.origin.y);
        _foot.autoresizingMask = NSViewWidthSizable;
        [_window.contentView addSubview:_foot];
    }
    [f setFrameSize:NSMakeSize(_scroll.contentSize.width, NSHeight(f.frame))];
    _scroll.documentView = f;
    [f scrollPoint:NSZeroPoint];
    _window.title = p.name;
    [_window recalculateKeyViewLoop];
    [NSUserDefaults.standardUserDefaults setObject:p.key forKey:@"Pane"];
}

- (void)show:(NSString *)key
{
    NSUInteger row = _window && _list.selectedRow >= 0 ? (NSUInteger)_list.selectedRow : 0;
    for (NSUInteger i = 0; i < _panes.count; i++)
        if ([_panes[i].key isEqualToString:key])
            row = i;
    if (!_window)
        [self makeWindow];
    if (_list.numberOfRows != (NSInteger)_panes.count)
        [_list reloadData];
    if (_list.selectedRow == (NSInteger)row)
        [self showSelected];
    else
        [_list selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
    [_window makeKeyAndOrderFront:nil];
}

- (void)showPane:(NSMenuItem *)i { [self show:i.representedObject]; }
/* (a question is about the pane it's asked over) */
- (BOOL)validateMenuItem:(NSMenuItem *)i { return i.action != @selector(showPane:) || !_window.attachedSheet; }

/* What macOS's links name (x-apple.systempreferences:PANE, with an anchor after a question mark); one that Finch
   has no pane for opens Settings as it was. */
static NSString *
pane_of(NSURL *link)
{
    NSString *text = [link.absoluteString componentsSeparatedByString:@":"].lastObject.stringByRemovingPercentEncoding.lowercaseString;
    text = [text componentsSeparatedByString:@"?"].firstObject;
    NSDictionary *panes = @{
        @"com.apple.preference.general" : @"appearance", @"com.apple.appearance-settings.extension" : @"appearance",
        @"com.apple.preference.keyboard" : @"keyboard", @"com.apple.keyboard-settings.extension" : @"keyboard",
        @"com.apple.preference.sound" : @"sound", @"com.apple.sound-settings.extension" : @"sound",
        @"com.apple.preference.network" : @"network", @"com.apple.network-settings.extension" : @"network",
        @"com.apple.preferences.users" : @"accounts", @"com.apple.users-groups-settings.extension" : @"accounts",
    };
    return panes[text ?: @""];
}

- (void)application:(NSApplication *)app openURLs:(NSArray<NSURL *> *)urls
{
    NSString *key = pane_of(urls.firstObject) ?: [NSUserDefaults.standardUserDefaults stringForKey:@"Pane"];
    if (_window.attachedSheet)
        [_window makeKeyAndOrderFront:nil];
    else if (_window)
        [self show:key];
    else
        _asked = key;
}

- (void)applicationWillFinishLaunching:(NSNotification *)n
{
    /* (here Tab goes to every control unless the user has said otherwise: it's where that is set) */
    [NSUserDefaults.standardUserDefaults registerDefaults:@{@"AppleKeyboardUIMode" : @2}];
    _panes = @[ [AppearancePane new], [KeyboardPane new], [SoundPane new], [NetworkPane new], [AccountsPane new], [AppsPane new] ];
    [self makeMenus];
}

- (void)applicationDidFinishLaunching:(NSNotification *)n
{
    [self show:_asked ?: [NSUserDefaults.standardUserDefaults stringForKey:@"Pane"]];
    [NSApp activateIgnoringOtherApps:YES];
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)app hasVisibleWindows:(BOOL)visible
{
    [_window makeKeyAndOrderFront:nil];
    return NO;
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)app { return YES; }
- (BOOL)applicationSupportsSecureRestorableState:(NSApplication *)app { return YES; }

@end

int
main(void)
{
    @autoreleasepool {
        static SettingsApp *delegate;
        delegate = [SettingsApp new];
        [NSApplication sharedApplication].delegate = delegate;
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        [NSApp run];
    }
    return 0;
}
