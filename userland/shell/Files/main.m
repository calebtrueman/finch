/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Files: the app, its menus, and what other apps ask of it. */
#import "Files.h"
#import <Carbon/Carbon.h>

@interface FilesApp : NSObject <NSApplicationDelegate, NSMenuDelegate>
@end

@implementation FilesApp

static NSURL *
home(void)
{
    return [NSURL fileURLWithPath:NSHomeDirectory() isDirectory:YES];
}

/* One command: its key with Command, and whatever else is held. */
static NSMenuItem *
item(NSMenu *m, NSString *title, SEL action, NSString *key, NSEventModifierFlags more)
{
    if (more & NSEventModifierFlagShift)
        key = key.uppercaseString; /* (what the key gives with Shift, which menus compare) */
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

static NSString *
key(unichar c)
{
    return [NSString stringWithCharacters:&c length:1];
}

- (void)makeMenus
{
    NSMenu *bar = [NSMenu new], *m = menu(bar, @"Files");
    enum { shift = NSEventModifierFlagShift, option = NSEventModifierFlagOption, control = NSEventModifierFlagControl };
    item(m, @"About Files", @selector(orderFrontStandardAboutPanel:), @"", 0);
    [m addItem:NSMenuItem.separatorItem];
    item(m, @"Empty Trash…", @selector(emptyTrash:), key(NSBackspaceCharacter), shift);
    [m addItem:NSMenuItem.separatorItem];
    item(m, @"Hide Files", @selector(hide:), @"h", 0);
    item(m, @"Hide Others", @selector(hideOtherApplications:), @"h", option);
    item(m, @"Show All", @selector(unhideAllApplications:), @"", 0);
    /* (it doesn't quit by itself: what is on the desktop is its) */

    m = menu(bar, @"File");
    item(m, @"New Window", @selector(newWindow:), @"n", 0);
    item(m, @"New Tab", @selector(newWindowForTab:), @"t", 0);
    item(m, @"New Folder", @selector(newFolder:), @"n", shift);
    item(m, @"Open", @selector(openSelected:), @"o", 0);
    item(m, @"Open in New Window", @selector(openApart:), @"o", option);
    item(m, @"Open in New Tab", @selector(openInTab:), @"o", control);
    item(m, @"Close", @selector(performClose:), @"w", 0);
    [m addItem:NSMenuItem.separatorItem];
    item(m, @"Get Info", @selector(infoSelected:), @"i", 0);
    item(m, @"Rename", @selector(renameSelected:), @"", 0);
    item(m, @"Duplicate", @selector(duplicateSelected:), @"d", 0);
    item(m, @"Quick Look", @selector(previewSelected:), @"y", 0);
    NSMenu *tags = [[NSMenu alloc] initWithTitle:@"Tags"];
    tags.delegate = self;
    fill_tag_menu(tags);
    item(m, @"Tags", nil, @"", 0).submenu = tags;
    [m addItem:NSMenuItem.separatorItem];
    item(m, @"Move to Trash", @selector(trashSelected:), key(NSBackspaceCharacter), 0);
    item(m, @"Put Back", @selector(putBack:), @"", 0);
    item(m, @"Eject", @selector(ejectHere:), @"e", 0);
    [m addItem:NSMenuItem.separatorItem];
    item(m, @"Search This Folder", @selector(findFiles:), @"f", 0);

    m = menu(bar, @"Edit");
    item(m, @"Undo", @selector(undo:), @"z", 0);
    item(m, @"Redo", @selector(redo:), @"z", shift);
    [m addItem:NSMenuItem.separatorItem];
    item(m, @"Cut", @selector(cut:), @"x", 0);
    item(m, @"Copy", @selector(copy:), @"c", 0);
    item(m, @"Paste", @selector(paste:), @"v", 0);
    item(m, @"Move Here", @selector(moveHere:), @"v", option);
    item(m, @"Select All", @selector(selectAll:), @"a", 0);

    m = menu(bar, @"View");
    item(m, @"as Icons", @selector(viewAsIcons:), @"1", 0);
    item(m, @"as List", @selector(viewAsList:), @"2", 0);
    [m addItem:NSMenuItem.separatorItem];
    NSMenu *sort = [[NSMenu alloc] initWithTitle:@"Sort By"];
    for (NSArray *s in @[ @[ @"Name", @"name" ], @[ @"Modified", @"modified" ], @[ @"Size", @"size" ], @[ @"Kind", @"kind" ] ])
        item(sort, s[0], @selector(sortBy:), @"", 0).representedObject = s[1];
    item(m, @"Sort By", nil, @"", 0).submenu = sort;
    item(m, @"Hidden Files", @selector(toggleHidden:), @">", shift);
    [m addItem:NSMenuItem.separatorItem];
    item(m, @"Tab Bar", @selector(toggleTabBar:), @"t", shift);

    m = menu(bar, @"Go");
    item(m, @"Back", @selector(goBack:), @"[", 0);
    item(m, @"Forward", @selector(goForward:), @"]", 0);
    item(m, @"Enclosing Folder", @selector(goUp:), key(NSUpArrowFunctionKey), 0);
    item(m, @"Open Selected", @selector(openSelected:), key(NSDownArrowFunctionKey), 0);
    [m addItem:NSMenuItem.separatorItem];
    NSArray *places = @[ @[ @"Home", @"", @"h", @(shift) ], @[ @"Desktop", @"Desktop", @"d", @(shift) ], @[ @"Documents", @"Documents", @"o", @(shift) ],
                         @[ @"Downloads", @"Downloads", @"l", @(option) ], @[ @"Applications", @"/Applications", @"a", @(shift) ], @[ @"Computer", @"/", @"c", @(shift) ],
                         @[ @"Trash", @".Trash", @"", @0 ] ];
    for (NSArray *p in places) {
        NSString *path = [p[1] hasPrefix:@"/"] ? p[1] : [NSHomeDirectory() stringByAppendingPathComponent:p[1]];
        item(m, p[0], @selector(goToPlace:), p[2], [p[3] unsignedIntegerValue]).representedObject = [NSURL fileURLWithPath:path isDirectory:YES];
    }

    [m addItem:NSMenuItem.separatorItem];
    item(m, @"Go to Folder…", @selector(goToFolder:), @"g", shift);

    m = menu(bar, @"Window");
    item(m, @"Minimize", @selector(performMiniaturize:), @"m", 0);
    item(m, @"Zoom", @selector(performZoom:), @"", 0);
    [m addItem:NSMenuItem.separatorItem];
    item(m, @"Previous Tab", @selector(selectPreviousTab:), @"\t", 0).keyEquivalentModifierMask = control | shift;
    item(m, @"Next Tab", @selector(selectNextTab:), @"\t", 0).keyEquivalentModifierMask = control;
    item(m, @"Move Tab to New Window", @selector(moveTabToNewWindow:), @"", 0);
    item(m, @"Merge All Windows", @selector(mergeAllWindows:), @"", 0);
    [m addItem:NSMenuItem.separatorItem];
    item(m, @"Bring All to Front", @selector(arrangeInFront:), @"", 0);
    NSApp.windowsMenu = m;
    NSApp.mainMenu = bar;
}

- (void)applicationWillFinishLaunching:(NSNotification *)n
{
    [self makeMenus];
    for (NSNumber *what in @[ @(kAEMakeObjectsVisible), @(kAESelect) ])
        [NSAppleEventManager.sharedAppleEventManager setEventHandler:self andSelector:@selector(reveal:reply:)
                                                       forEventClass:kAEMiscStandards andEventID:what.unsignedIntValue];
    clear_unfinished();
    [Browser showDesktop];
}

- (void)menuNeedsUpdate:(NSMenu *)m { fill_tag_menu(m); } /* (there may be a new one) */

/* What Finder is sent to show where files are. */
- (void)reveal:(NSAppleEventDescriptor *)event reply:(NSAppleEventDescriptor *)reply
{
    NSAppleEventDescriptor *list = [[event paramDescriptorForKeyword:keyDirectObject] coerceToDescriptorType:typeAEList];
    NSMutableArray *urls = [NSMutableArray array];
    for (NSInteger i = 1; i <= list.numberOfItems; i++) {
        NSURL *u = [[list descriptorAtIndex:i] coerceToDescriptorType:typeFileURL].fileURLValue;
        if (u && [NSFileManager.defaultManager fileExistsAtPath:u.path])
            [urls addObject:u];
    }
    if (urls.count)
        [Browser reveal:urls];
    [NSApp activateIgnoringOtherApps:YES];
}

/* Folders are shown. A document, which an app gives to what it takes for Finder, is opened in its own app,
   or, without one, shown where it is. */
- (void)application:(NSApplication *)app openURLs:(NSArray<NSURL *> *)urls
{
    NSMutableArray *others = [NSMutableArray array];
    for (NSURL *u in urls) {
        BOOL directory = NO;
        if (u.isFileURL && [NSFileManager.defaultManager fileExistsAtPath:u.path isDirectory:&directory] && directory)
            [Browser show:u];
        else if (u.isFileURL && [NSWorkspace.sharedWorkspace URLForApplicationToOpenURL:u])
            [NSWorkspace.sharedWorkspace openURL:u];
        else if (u.isFileURL)
            [others addObject:u];
    }
    if (others.count)
        [Browser reveal:others];
}

static BOOL
has_window(void)
{
    for (NSWindow *w in NSApp.windows)
        if ([w.windowController isKindOfClass:Browser.class] && (w.visible || w.miniaturized))
            return YES;
    return NO;
}

- (void)newWindow:(id)sender
{
    id b = NSApp.keyWindow.windowController;
    [Browser open:[b isKindOfClass:Browser.class] ? ((Browser *)b).folder : home()];
}

/* With the session it starts for the desktop alone (org.finch.files.plist). */
- (BOOL)applicationShouldOpenUntitledFile:(NSApplication *)app
{
    static BOOL started;
    BOOL quietly = !started && [NSProcessInfo.processInfo.arguments containsObject:@"--desktop"];
    started = YES;
    return !quietly && !has_window();
}
- (BOOL)applicationOpenUntitledFile:(NSApplication *)app
{
    [Browser open:home()];
    return YES;
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)app hasVisibleWindows:(BOOL)visible
{
    if (!has_window())
        [Browser open:home()];
    return YES;
}

/* With no window there's still what is about the app as a whole. */
- (void)goToPlace:(NSMenuItem *)i { [Browser show:i.representedObject]; }
- (void)goToFolder:(id)sender { [[Browser open:home()] goToFolder:sender]; }
- (void)newWindowForTab:(id)sender { [Browser open:home()]; }

- (BOOL)applicationSupportsSecureRestorableState:(NSApplication *)app { return YES; }

@end

int
main(void)
{
    @autoreleasepool {
        static FilesApp *delegate;
        delegate = [FilesApp new];
        [NSApplication sharedApplication].delegate = delegate;
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        [NSApp run];
    }
    return 0;
}
