/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Keyboard layouts, as Text Input Sources has them: those there are to choose from, and the one in use. */
#import "Settings.h"
#import <Carbon/Carbon.h>

@interface KeyboardPane () <NSTableViewDataSource, NSTableViewDelegate>
@end

@implementation KeyboardPane {
    NSPopUpButton *_now;
    PaneTable *_list;
    NSButton *_tab;
    NSArray *_all;
}

- (NSString *)key { return @"keyboard"; }
- (NSString *)name { return @"Keyboard"; }
- (NSString *)symbol { return @"keyboard"; }

static NSString *
title(id source)
{
    return (__bridge NSString *)TISGetInputSourceProperty((__bridge TISInputSourceRef)source, kTISPropertyLocalizedName);
}

static BOOL
is(id source, CFStringRef what)
{
    return CFBooleanGetValue(TISGetInputSourceProperty((__bridge TISInputSourceRef)source, what));
}

- (void)fill:(Form *)f
{
    _now = popup(@"Layout in use", self, @selector(use:));
    _list = [[PaneTable alloc] initWithFrame:NSMakeRect(0, 0, 260, 220)];
    NSTableColumn *c = [[NSTableColumn alloc] initWithIdentifier:@"layout"];
    c.width = 250;
    [_list addTableColumn:c];
    _list.headerView = nil;
    _list.rowHeight = 24;
    _list.columnAutoresizingStyle = NSTableViewLastColumnOnlyAutoresizingStyle;
    _list.backgroundColor = NSColor.clearColor;
    _list.dataSource = self;
    _list.delegate = self;
    _list.target = self;
    [_list setAccessibilityLabel:@"Layouts to choose from"];
    [f heading:@"Layout"];
    [f row:@"In use" control:_now wide:NO];
    [f row:@"To choose from" control:[[ListFrame alloc] initWithFrame:NSMakeRect(0, 0, 260, 224) list:_list back:NSColor.controlBackgroundColor border:YES] wide:YES];
    [f note:@"Those chosen here come first in the session menu, under Keyboard."];
    _tab = [NSButton checkboxWithTitle:@"Tab goes to every control" target:self action:@selector(setTab:)];
    [f heading:@"Without a pointer"];
    [f row:@"" control:_tab wide:NO];
    [f note:@"Otherwise it goes to text and lists only. An app that is open takes this up when it’s next opened."];
    for (NSString *n in @[ (__bridge NSString *)kTISNotifySelectedKeyboardInputSourceChanged, (__bridge NSString *)kTISNotifyEnabledKeyboardInputSourcesChanged ])
        [NSDistributedNotificationCenter.defaultCenter addObserver:self selector:@selector(refresh) name:n object:nil];
    /* (from the window server) */
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(refresh) name:NSTextInputContextKeyboardSelectionDidChangeNotification object:nil];
}

/* macOS's name for it, which AppKit asks for (-[NSApplication isFullKeyboardAccessEnabled]) */
static const CFStringRef kTab = CFSTR("AppleKeyboardUIMode");

- (void)setTab:(id)sender
{
    CFPreferencesSetValue(kTab, _tab.state == NSControlStateValueOn ? (__bridge CFNumberRef) @2 : NULL, kCFPreferencesAnyApplication,
                          kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    if (!CFPreferencesSynchronize(kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost))
        NSBeep();
    [self refresh];
}

- (void)refresh
{
    id tab = CFBridgingRelease(CFPreferencesCopyValue(kTab, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost));
    _tab.state = [tab respondsToSelector:@selector(integerValue)] && ([tab integerValue] & 2) ? NSControlStateValueOn : NSControlStateValueOff;
    _all = [CFBridgingRelease(TISCreateInputSourceList(NULL, true)) sortedArrayUsingComparator:^(id a, id b) { return [title(a) localizedStandardCompare:title(b)]; }];
    [_now removeAllItems];
    for (id s in _all)
        if (is(s, kTISPropertyInputSourceIsEnabled) || is(s, kTISPropertyInputSourceIsSelected)) {
            [_now addItemWithTitle:title(s)];
            _now.lastItem.representedObject = s;
            if (is(s, kTISPropertyInputSourceIsSelected))
                [_now selectItem:_now.lastItem];
        }
    if (_list.numberOfRows != (NSInteger)_all.count)
        [_list reloadData];
    else
        [_list enumerateAvailableRowViewsUsingBlock:^(NSTableRowView *r, NSInteger row) { [self show:row in:[r viewAtColumn:0]]; }];
}

- (void)use:(id)sender
{
    if (TISSelectInputSource((__bridge TISInputSourceRef)_now.selectedItem.representedObject) != noErr)
        NSBeep();
    [self refresh];
}

- (void)setRow:(NSInteger)row on:(BOOL)on
{
    TISInputSourceRef s = (__bridge TISInputSourceRef)_all[(NSUInteger)row];
    if ((on ? TISEnableInputSource(s) : TISDisableInputSource(s)) != noErr)
        NSBeep(); /* (there's always one) */
    [self refresh];
}

- (void)toggle:(NSButton *)b { [self setRow:[_list rowForView:b] on:b.state == NSControlStateValueOn]; }
- (void)toggleSelected:(id)sender { [self setRow:_list.selectedRow on:!is(_all[(NSUInteger)_list.selectedRow], kTISPropertyInputSourceIsEnabled)]; }

- (NSInteger)numberOfRowsInTableView:(NSTableView *)t { return (NSInteger)_all.count; }

- (void)show:(NSInteger)row in:(NSView *)v
{
    NSButton *b = v.subviews.firstObject;
    b.title = title(_all[(NSUInteger)row]);
    b.state = is(_all[(NSUInteger)row], kTISPropertyInputSourceIsEnabled) ? NSControlStateValueOn : NSControlStateValueOff;
}

- (NSView *)tableView:(NSTableView *)t viewForTableColumn:(NSTableColumn *)c row:(NSInteger)row
{
    NSTableCellView *v = [t makeViewWithIdentifier:@"layout" owner:nil];
    if (!v) {
        v = [[NSTableCellView alloc] initWithFrame:NSMakeRect(0, 0, 240, 24)];
        v.identifier = @"layout";
        NSButton *b = [NSButton checkboxWithTitle:@"" target:self action:@selector(toggle:)];
        b.frame = NSMakeRect(0, 3, 240, 18);
        b.autoresizingMask = NSViewWidthSizable;
        b.refusesFirstResponder = YES; /* (the list has the keyboard: the space bar) */
        [v addSubview:b];
    }
    [self show:row in:v];
    return v;
}

@end
