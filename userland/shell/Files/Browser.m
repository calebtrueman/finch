/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* A window on a folder. */
#import "Files.h"
#import <QuickLookUI/QuickLookUI.h>
#include <fcntl.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <unistd.h>

static NSMutableArray<Browser *> *browsers;

#pragma mark - Dropping

static NSArray<NSURL *> *
files_on(NSPasteboard *pb)
{
    return [pb readObjectsForClasses:@[ NSURL.class ] options:@{NSPasteboardURLReadingFileURLsOnlyKey : @YES}] ?: @[];
}

/* As on macOS: a move within a volume, a copy to another; Option (only copying is allowed then)
   copies, Command moves. */
NSDragOperation
drop_operation(id<NSDraggingInfo> info, NSURL *folder)
{
    NSArray<NSURL *> *files = files_on(info.draggingPasteboard);
    NSDragOperation may = info.draggingSourceOperationMask;
    BOOL can_move = may & (NSDragOperationMove | NSDragOperationGeneric), can_copy = may & NSDragOperationCopy;
    NSDragOperation move = may & NSDragOperationMove ? NSDragOperationMove : NSDragOperationGeneric;
    if (!files.count)
        return NSDragOperationNone;
    if (same_file(folder, trash_folder())) {
        for (NSURL *u in files)
            if (is_in_trash(u))
                return NSDragOperationNone;
        return can_move ? move : may & NSDragOperationDelete ? NSDragOperationDelete : NSDragOperationNone;
    }
    if (access(folder.fileSystemRepresentation, W_OK) != 0)
        return NSDragOperationNone;
    struct stat to, from;
    if (stat(folder.fileSystemRepresentation, &to) != 0)
        return NSDragOperationNone;
    BOOL together = YES, here = YES, held = NO;
    for (NSURL *u in files) {
        NSURL *in = u.URLByDeletingLastPathComponent;
        if (same_file(u, folder))
            return NSDragOperationNone;
        together &= lstat(u.fileSystemRepresentation, &from) == 0 && from.st_dev == to.st_dev;
        here &= same_file(in, folder);
        held |= access(in.fileSystemRepresentation, W_OK) != 0;
    }
    if (here && !(can_copy && !can_move))
        return NSDragOperationNone; /* it's there already */
    if (can_move && !held && (together || !can_copy))
        return move;
    return can_copy ? NSDragOperationCopy : NSDragOperationNone;
}

#pragma mark - Places

@interface Place : NSObject
@property (copy) NSString *name, *symbol;
@property (copy) NSURL *url; /* nil: a heading, or a tag */
@property (copy) NSString *tag;
@property BOOL leaves;       /* a volume that can be ejected */
@end
@implementation Place
@end

static Place *
place(NSString *name, NSURL *url, NSString *symbol)
{
    Place *p = [Place new];
    p.name = name;
    p.url = url;
    p.symbol = symbol;
    return p;
}

static NSArray<Place *> *
all_places(void)
{
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *home = [NSURL fileURLWithPath:NSHomeDirectory() isDirectory:YES];
    NSMutableArray *a = [NSMutableArray arrayWithObjects:place(@"Places", nil, nil), place(@"Home", home, @"house"), nil];
    NSArray *folders = @[ @[ @"Desktop", @"display" ], @[ @"Documents", @"doc" ], @[ @"Downloads", @"square.and.arrow.down" ],
                          @[ @"Pictures", @"photo" ], @[ @"Music", @"speaker.wave.2" ], @[ @"Movies", @"film" ] ];
    for (NSArray *f in folders) {
        NSURL *u = [home URLByAppendingPathComponent:f[0] isDirectory:YES];
        if ([fm fileExistsAtPath:u.path])
            [a addObject:place(f[0], u, f[1])];
    }
    [a addObject:place(@"Applications", [NSURL fileURLWithPath:@"/Applications" isDirectory:YES], @"square.grid.2x2")];
    [a addObject:place(@"Trash", trash_folder(), @"trash")];
    [a addObject:place(@"Volumes", nil, nil)];
    [a addObject:place(shown_name([NSURL fileURLWithPath:@"/"]), [NSURL fileURLWithPath:@"/" isDirectory:YES], @"rectangle.bottomthird.inset")];
    for (NSURL *u in volumes()) {
        [a addObject:place(shown_name(u), u, @"rectangle.bottomthird.inset")];
        ((Place *)a.lastObject).leaves = YES;
    }
    NSArray *tags = given_tags();
    if (tags.count)
        [a addObject:place(@"Tags", nil, nil)];
    for (NSString *t in tags) {
        [a addObject:place(t, nil, nil)];
        ((Place *)a.lastObject).tag = t;
    }
    return a;
}

@interface EjectButton : NSButton
@property (strong) NSURL *representedObject;
@end
@implementation EjectButton
@end

#pragma mark - Browser

@interface Browser () <NSWindowDelegate, NSToolbarDelegate, NSTableViewDataSource, NSTableViewDelegate, NSCollectionViewDataSource,
                       NSCollectionViewDelegate, NSTextFieldDelegate, NSMenuItemValidation, NSSplitViewDelegate, FileKeys,
                       QLPreviewPanelDataSource, QLPreviewPanelDelegate>
- (void)undo:(id)sender;
- (void)redo:(id)sender;
@end

/* (NSWindow has an undo of its own, which would be asked before its controller) */
@interface RootView : NSView
@property (weak) Browser *browser;
@property BOOL clear;
@end
@implementation RootView
- (void)undo:(id)sender { [self.browser undo:sender]; }
- (void)redo:(id)sender { [self.browser redo:sender]; }
- (BOOL)validateMenuItem:(NSMenuItem *)item { return [self.browser validateMenuItem:item]; }
- (void)drawRect:(NSRect)dirty
{
    if (self.clear)
        return;
    [NSColor.windowBackgroundColor setFill];
    NSRectFill(dirty);
}
@end

enum { FOOT = 28, WORK = 34 };

@implementation Browser {
    NSURL *_folder;
    NSMutableArray<NSURL *> *_back, *_forward;
    NSArray<FileItem *> *_items;      /* as shown, in order */
    NSArray<Place *> *_places;
    BOOL _icons, _hidden;
    /* views */
    FileTable *_table;
    FileGrid *_grid;
    PlaceTable *_sidebar;
    FocusFrame *_tableFrame, *_gridFrame;
    NSView *_main, *_foot;
    PathBar *_path;
    NSTextField *_status, *_empty;
    WorkLine *_workLine;
    NSSegmentedControl *_ways, *_views;
    NSSearchField *_search;
    NSTableColumn *_whereColumn;
    /* listing */
    NSUInteger _listing;              /* the listing now wanted; others' results are dropped */
    dispatch_source_t _watch;
    NSArray<dispatch_source_t> *_watchToo; /* the volumes' Trashes, shown with the user's */
    FSEventStreamRef _below;               /* what happens to the files themselves, and in the folders below */
    BOOL _searchingAgain;
    BOOL _searching;
    NSTimeInterval _searchNext; /* not to search again before */
    BOOL _changing;                   /* a reload is on its way */
    NSArray<NSURL *> *_wanted;        /* to be selected once they're listed */
    BOOL _renames;                    /* and renamed */
    NSError *_trouble;
    BOOL _selecting;
    /* renaming */
    NSTextField *_editor;
    NSURL *_edited;
    BOOL _stale;
    NSMutableArray<Work *> *_works;
    /* what is on the desktop: no frame, no list, and folders open in windows */
    BOOL _desktop;
    DesktopLayout *_cells;
    NSPanel *_workPanel;
}

+ (void)showDesktop
{
    static Browser *desktop;
    if (!desktop)
        desktop = [[self alloc] initDesktop];
    [desktop.window orderFront:nil];
}

- (instancetype)initDesktop
{
    if (!(self = [super initWithWindow:desktop_window()]))
        return nil;
    _desktop = _icons = YES;
    _back = [NSMutableArray array];
    _forward = [NSMutableArray array];
    _works = [NSMutableArray array];
    _items = @[];
    self.shouldCascadeWindows = NO;
    self.window.delegate = self;
    NSRect r = self.window.contentView.bounds;
    r.size.height -= 2; /* (the active one's line) */
    RootView *root = [[RootView alloc] initWithFrame:r];
    root.browser = self;
    root.clear = YES;
    root.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [self.window.contentView addSubview:root];
    _cells = [DesktopLayout new];
    _grid = [self gridWithLayout:_cells frame:root.bounds];
    _grid.backgroundColors = @[ NSColor.clearColor ];
    _grid.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [_grid setAccessibilityLabel:@"Desktop"];
    [root addSubview:_grid];
    self.window.initialFirstResponder = _grid;
    [self.window makeFirstResponder:_grid];
    _folder = [[NSURL fileURLWithPath:NSHomeDirectory() isDirectory:YES] URLByAppendingPathComponent:@"Desktop" isDirectory:YES];
    [NSFileManager.defaultManager createDirectoryAtURL:_folder withIntermediateDirectories:YES attributes:nil error:NULL];
    [self watch];
    [self reload];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(changed) name:TagsChanged object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(screenChanged:) name:NSApplicationDidChangeScreenParametersNotification object:nil];
    return self;
}

- (void)screenChanged:(NSNotification *)n
{
    [self.window setFrame:NSScreen.mainScreen.visibleFrame display:YES];
    [_cells invalidateLayout];
}

/* (a question can't hang on the desktop) */
- (void)show:(NSAlert *)a then:(void (^)(NSModalResponse))then
{
    if (self.window.visible && !_desktop) {
        [a beginSheetModalForWindow:self.window completionHandler:then];
        return;
    }
    NSModalResponse r = [a runModal];
    if (then)
        then(r);
}

- (NSURL *)folder { return _folder; }

+ (Browser *)open:(NSURL *)folder
{
    Browser *b = [[self alloc] initWithFolder:folder];
    if (!browsers)
        browsers = [NSMutableArray array];
    [browsers addObject:b];
    [b showWindow:nil];
    return b;
}

+ (void)show:(NSURL *)folder
{
    for (Browser *b in browsers)
        if (same_file(b.folder, folder)) {
            [b.window makeKeyAndOrderFront:nil];
            return;
        }
    [self open:folder];
}

+ (void)reveal:(NSArray<NSURL *> *)items
{
    NSMutableArray<NSURL *> *folders = [NSMutableArray array];
    NSMutableDictionary<NSURL *, NSMutableArray *> *by = [NSMutableDictionary dictionary];
    for (NSURL *u in items) {
        NSURL *in = u.path.length > 1 ? u.URLByDeletingLastPathComponent : u;
        if (!by[in]) {
            by[in] = [NSMutableArray array];
            [folders addObject:in];
        }
        [by[in] addObject:u];
    }
    for (NSURL *in in folders) {
        Browser *b = nil;
        for (Browser *x in browsers)
            if (same_file(x.folder, in))
                b = x;
        b = b ?: [self open:in];
        [b.window makeKeyAndOrderFront:nil];
        for (NSURL *u in by[in])
            if (!b->_hidden && [u.lastPathComponent hasPrefix:@"."])
                b->_hidden = YES;
        [b select:by[in]];
    }
}

- (instancetype)initWithFolder:(NSURL *)folder
{
    NSRect r = NSMakeRect(0, 0, 780, 480);
    NSWindow *w = [[NSWindow alloc] initWithContentRect:r
                                              styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable |
                                                        NSWindowStyleMaskResizable
                                                backing:NSBackingStoreBuffered defer:NO];
    if (!(self = [super initWithWindow:w]))
        return nil;
    _back = [NSMutableArray array];
    _forward = [NSMutableArray array];
    _works = [NSMutableArray array];
    _items = @[];
    _icons = [[NSUserDefaults.standardUserDefaults stringForKey:@"View"] isEqualToString:@"Icons"];
    _hidden = [NSUserDefaults.standardUserDefaults boolForKey:@"ShowHidden"];
    w.releasedWhenClosed = NO;
    self.shouldCascadeWindows = NO; /* (placed below, beside the others) */
    w.delegate = self;
    w.minSize = NSMakeSize(480, 260);
    NSSize room = (w.screen ?: NSScreen.mainScreen).visibleFrame.size;
    [w setContentSize:NSMakeSize(MIN(780, room.width - 24), MIN(480, room.height - 80))];
    [self makeViews];
    NSToolbar *bar = [[NSToolbar alloc] initWithIdentifier:@"Files"];
    bar.delegate = self;
    bar.displayMode = NSToolbarDisplayModeIconOnly;
    w.toolbarStyle = NSWindowToolbarStyleUnified;
    w.toolbar = bar;
    if (![w setFrameUsingName:@"Files"])
        [w center];
    if (browsers.count) {
        NSRect f = browsers.lastObject.window.frame;
        [w setFrameTopLeftPoint:NSMakePoint(NSMinX(f) + 24, NSMaxY(f) - 24)];
    }
    [w setFrameAutosaveName:@"Files"];
    w.tabbingIdentifier = @"Files";
    [self arrangePlaces];
    [self goTo:folder];
    [self focusList];
    for (NSNotificationName n in @[ NSWorkspaceDidMountNotification, NSWorkspaceDidUnmountNotification, NSWorkspaceDidRenameVolumeNotification ])
        [NSWorkspace.sharedWorkspace.notificationCenter addObserver:self selector:@selector(volumesChanged:) name:n object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(changed) name:TagsChanged object:nil];
    return self;
}

- (void)volumesChanged:(NSNotification *)n
{
    [self arrangePlaces];
    if (![NSFileManager.defaultManager fileExistsAtPath:_folder.path]) /* (it was on one that has gone) */
        [self goTo:[NSURL fileURLWithPath:NSHomeDirectory() isDirectory:YES]];
    else if (same_file(_folder, trash_folder()))
        [self watch], [self changed];
    clear_unfinished(); /* (there may be some on a volume that has come) */
}

- (void)windowWillClose:(NSNotification *)n
{
    [NSWorkspace.sharedWorkspace.notificationCenter removeObserver:self];
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [self unwatch];
    _listing++;
    if (QLPreviewPanel.sharedPreviewPanelExists && QLPreviewPanel.sharedPreviewPanel.dataSource == self)
        [QLPreviewPanel.sharedPreviewPanel orderOut:nil];
    [browsers removeObject:self]; /* (what it was doing goes on, and keeps it until it's done) */
}

- (void)windowDidBecomeKey:(NSNotification *)n
{
    if (!_desktop)
        [self arrangePlaces];
    [self changed];
}

#pragma mark Views

- (NSTableColumn *)column:(NSString *)key title:(NSString *)title width:(CGFloat)width ascending:(BOOL)up
{
    NSTableColumn *c = [[NSTableColumn alloc] initWithIdentifier:key];
    c.title = title;
    c.width = width;
    c.minWidth = 50;
    c.resizingMask = [key isEqualToString:@"name"] ? NSTableColumnAutoresizingMask | NSTableColumnUserResizingMask : NSTableColumnUserResizingMask;
    c.sortDescriptorPrototype = [NSSortDescriptor sortDescriptorWithKey:key ascending:up];
    return c;
}

- (FileGrid *)gridWithLayout:(NSCollectionViewLayout *)layout frame:(NSRect)frame
{
    FileGrid *g = [[FileGrid alloc] initWithFrame:frame];
    g.keys = self;
    g.collectionViewLayout = layout;
    g.selectable = YES;
    g.allowsMultipleSelection = YES;
    [g registerClass:GridItem.class forItemWithIdentifier:@"item"];
    g.dataSource = self;
    g.delegate = self;
    [g setAccessibilityLabel:@"Files"];
    [g registerForDraggedTypes:@[ NSPasteboardTypeFileURL ]];
    [g setDraggingSourceOperationMask:NSDragOperationEvery forLocal:YES];
    [g setDraggingSourceOperationMask:NSDragOperationCopy | NSDragOperationMove | NSDragOperationLink | NSDragOperationGeneric | NSDragOperationDelete forLocal:NO];
    return g;
}

- (void)makeViews
{
    NSRect r = [self.window contentRectForFrameRect:self.window.frame];
    r.origin = NSZeroPoint;
    RootView *root = [[RootView alloc] initWithFrame:r];
    root.browser = self;
    self.window.contentView = root;
    NSSplitView *split = [[NSSplitView alloc] initWithFrame:r];
    split.vertical = YES;
    split.dividerStyle = NSSplitViewDividerStyleThin;
    split.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    split.delegate = self;
    [root addSubview:split];

    _sidebar = [[PlaceTable alloc] initWithFrame:NSMakeRect(0, 0, 156, NSHeight(r))];
    NSTableColumn *c = [[NSTableColumn alloc] initWithIdentifier:@"place"];
    c.width = 130;
    c.resizingMask = NSTableColumnAutoresizingMask;
    [_sidebar addTableColumn:c];
    _sidebar.headerView = nil;
    _sidebar.columnAutoresizingStyle = NSTableViewLastColumnOnlyAutoresizingStyle;
    _sidebar.style = NSTableViewStyleSourceList;
    _sidebar.backgroundColor = NSColor.clearColor;
    _sidebar.dataSource = self;
    _sidebar.delegate = self;
    _sidebar.floatsGroupRows = NO;
    [_sidebar setAccessibilityLabel:@"Places"];
    [_sidebar registerForDraggedTypes:@[ NSPasteboardTypeFileURL ]];
    __weak Browser *this = self;
    _sidebar.menuOfRow = ^NSMenu *(NSInteger row) { return [this menuOfPlace:row]; };
    [split addSubview:[[FocusFrame alloc] initWithFrame:NSMakeRect(0, 0, 160, NSHeight(r)) list:_sidebar]];

    _main = [[NSView alloc] initWithFrame:NSMakeRect(161, 0, NSWidth(r) - 161, NSHeight(r))];
    [split addSubview:_main];
    CGFloat w = NSWidth(_main.frame), h = NSHeight(_main.frame);
    NSRect lists = NSMakeRect(0, FOOT, w, h - FOOT);

    _table = [[FileTable alloc] initWithFrame:lists];
    _table.keys = self;
    [_table addTableColumn:[self column:@"name" title:@"Name" width:210 ascending:YES]];
    [_table addTableColumn:[self column:@"modified" title:@"Modified" width:130 ascending:NO]];
    [_table addTableColumn:[self column:@"size" title:@"Size" width:70 ascending:NO]];
    [_table addTableColumn:[self column:@"kind" title:@"Kind" width:120 ascending:YES]];
    _whereColumn = [self column:@"where" title:@"Where" width:150 ascending:YES];
    _whereColumn.hidden = YES;
    [_table addTableColumn:_whereColumn];
    [_table tableColumnWithIdentifier:@"size"].headerCell.alignment = NSTextAlignmentRight;
    _table.style = NSTableViewStyleFullWidth;
    _table.rowHeight = 24;
    _table.intercellSpacing = NSMakeSize(8, 0);
    _table.columnAutoresizingStyle = NSTableViewFirstColumnOnlyAutoresizingStyle;
    _table.allowsMultipleSelection = YES;
    _table.dataSource = self;
    _table.delegate = self;
    _table.target = self;
    _table.doubleAction = @selector(openClicked:);
    NSString *key = [NSUserDefaults.standardUserDefaults stringForKey:@"SortBy"];
    if (![_table tableColumnWithIdentifier:key ?: @""])
        key = @"name";
    NSNumber *up = [NSUserDefaults.standardUserDefaults objectForKey:@"SortAscending"];
    _table.sortDescriptors = @[ [NSSortDescriptor sortDescriptorWithKey:key ascending:up ? up.boolValue : YES] ];
    [_table setAccessibilityLabel:@"Files"];
    [_table registerForDraggedTypes:@[ NSPasteboardTypeFileURL ]];
    [_table setDraggingSourceOperationMask:NSDragOperationEvery forLocal:YES];
    [_table setDraggingSourceOperationMask:NSDragOperationCopy | NSDragOperationMove | NSDragOperationLink | NSDragOperationGeneric | NSDragOperationDelete
                                  forLocal:NO];
    _tableFrame = [[FocusFrame alloc] initWithFrame:lists list:_table];

    NSCollectionViewFlowLayout *flow = [NSCollectionViewFlowLayout new];
    flow.itemSize = NSMakeSize(116, 116);
    flow.minimumInteritemSpacing = 4;
    flow.minimumLineSpacing = 4;
    flow.sectionInset = NSEdgeInsetsMake(10, 10, 10, 10);
    _grid = [self gridWithLayout:flow frame:lists];
    _grid.backgroundColors = @[ _table.backgroundColor ];
    _gridFrame = [[FocusFrame alloc] initWithFrame:lists list:_grid];
    for (NSView *v in @[ _tableFrame, _gridFrame ]) {
        v.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        [_main addSubview:v];
    }

    _empty = [NSTextField labelWithString:@""];
    _empty.alignment = NSTextAlignmentCenter;
    _empty.textColor = NSColor.secondaryLabelColor;
    _empty.frame = NSMakeRect(20, NSMidY(lists), w - 40, 18);
    _empty.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin | NSViewMaxYMargin;
    [_main addSubview:_empty];

    _workLine = [[WorkLine alloc] initWithFrame:NSMakeRect(0, FOOT, w, WORK)];
    _workLine.autoresizingMask = NSViewWidthSizable;
    _workLine.hidden = YES;
    [_main addSubview:_workLine];

    NSBox *rule = [[NSBox alloc] initWithFrame:NSMakeRect(0, FOOT - 1, w, 1)];
    rule.boxType = NSBoxSeparator;
    rule.autoresizingMask = NSViewWidthSizable;
    [_main addSubview:rule];
    _path = [[PathBar alloc] initWithFrame:NSMakeRect(8, 4, w - 8 - 240, 20)];
    _path.autoresizingMask = NSViewWidthSizable;
    __weak Browser *me = self;
    _path.go = ^(NSURL *u) { [me go:u]; };
    _path.dragged = ^(id<NSDraggingInfo> info, NSURL *folder, BOOL dropped) {
        return dropped ? ([me drop:info into:folder] ? NSDragOperationMove : NSDragOperationNone) : drop_operation(info, folder);
    };
    [_main addSubview:_path];
    _status = plain_label(@"");
    _status.font = technical_font(10);
    _status.textColor = NSColor.secondaryLabelColor;
    _status.alignment = NSTextAlignmentRight;
    _status.frame = NSMakeRect(w - 236, 6, 226, 15);
    _status.autoresizingMask = NSViewMinXMargin;
    [_main addSubview:_status];
    [self showView];
}

- (CGFloat)splitView:(NSSplitView *)s constrainMinCoordinate:(CGFloat)min ofSubviewAt:(NSInteger)i { return 120; }
- (CGFloat)splitView:(NSSplitView *)s constrainMaxCoordinate:(CGFloat)max ofSubviewAt:(NSInteger)i { return 260; }
- (BOOL)splitView:(NSSplitView *)s shouldAdjustSizeOfSubview:(NSView *)v { return v == _main; }

- (void)showView
{
    _tableFrame.hidden = _icons;
    _gridFrame.hidden = !_icons;
    _views.selectedSegment = _icons ? 0 : 1;
    NSView *list = _icons ? _grid : _table;
    _sidebar.nextKeyView = list;
    list.nextKeyView = _search ?: (NSView *)_sidebar;
    _search.nextKeyView = _sidebar;
    self.window.initialFirstResponder = list;
}

- (void)focusList { [self.window makeFirstResponder:_icons ? _grid : _table]; }

- (BOOL)listFocused
{
    id r = self.window.firstResponder;
    return r == _grid || r == _table;
}

#pragma mark Toolbar

- (NSArray *)toolbarDefaultItemIdentifiers:(NSToolbar *)bar { return @[ @"ways", NSToolbarFlexibleSpaceItemIdentifier, @"views", @"search" ]; }
- (NSArray *)toolbarAllowedItemIdentifiers:(NSToolbar *)bar { return [self toolbarDefaultItemIdentifiers:bar]; }

static NSImage *
symbol(NSString *name, NSString *says)
{
    return [NSImage imageWithSystemSymbolName:name accessibilityDescription:says];
}

- (NSToolbarItem *)toolbar:(NSToolbar *)bar itemForItemIdentifier:(NSToolbarItemIdentifier)key willBeInsertedIntoToolbar:(BOOL)flag
{
    if ([key isEqualToString:@"search"]) {
        NSSearchToolbarItem *i = [[NSSearchToolbarItem alloc] initWithItemIdentifier:key];
        _search = i.searchField;
        _search.placeholderString = @"Search this folder";
        _search.target = self;
        _search.action = @selector(searchChanged:);
        _search.delegate = (id)self;
        i.preferredWidthForSearchField = 180;
        [self showView];
        return i;
    }
    NSToolbarItem *i = [[NSToolbarItem alloc] initWithItemIdentifier:key];
    if ([key isEqualToString:@"ways"]) {
        _ways = [NSSegmentedControl segmentedControlWithImages:@[ symbol(@"chevron.left", @"Back"), symbol(@"chevron.right", @"Forward") ]
                                                  trackingMode:NSSegmentSwitchTrackingMomentary target:self action:@selector(way:)];
        i.label = @"Back and Forward";
        i.navigational = YES;
        i.view = _ways;
        [self showWays];
    } else {
        _views = [NSSegmentedControl segmentedControlWithImages:@[ symbol(@"square.grid.2x2", @"Icons"), symbol(@"list.bullet", @"List") ]
                                                   trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(viewChosen:)];
        _views.selectedSegment = _icons ? 0 : 1;
        i.label = @"View";
        i.view = _views;
    }
    return i;
}

- (void)way:(NSSegmentedControl *)s
{
    if (s.selectedSegment == 1)
        [self goForward:nil];
    else
        [self goBack:nil];
}

- (void)viewChosen:(NSSegmentedControl *)s { [self setIcons:s.selectedSegment == 0]; }

- (void)showWays
{
    [_ways setEnabled:_back.count > 0 forSegment:0];
    [_ways setEnabled:_forward.count > 0 forSegment:1];
}

- (void)setIcons:(BOOL)icons
{
    if (icons == _icons)
        return;
    NSArray *selected = [self.selected valueForKey:@"url"];
    BOOL focused = self.listFocused;
    _icons = icons;
    [NSUserDefaults.standardUserDefaults setObject:icons ? @"Icons" : @"List" forKey:@"View"];
    [self showView];
    [self showItems:_items selecting:selected];
    if (focused)
        [self focusList];
}

- (void)viewAsIcons:(id)sender { [self setIcons:YES]; }
- (void)viewAsList:(id)sender { [self setIcons:NO]; }

- (void)toggleHidden:(id)sender
{
    _hidden = !_hidden;
    [NSUserDefaults.standardUserDefaults setBool:_hidden forKey:@"ShowHidden"];
    [self reload];
}

- (void)sortBy:(NSMenuItem *)item
{
    if (_desktop) { /* put in order once; from there on each stays where it is */
        [NSUserDefaults.standardUserDefaults setObject:item.representedObject forKey:@"DesktopSortBy"];
        [self showItems:[self sorted:_items] selecting:self.selectedURLs];
        [_cells arrange];
        return;
    }
    NSSortDescriptor *s = [_table tableColumnWithIdentifier:item.representedObject].sortDescriptorPrototype;
    if (s)
        _table.sortDescriptors = @[ s ];
}

#pragma mark Going places

- (void)goTo:(NSURL *)folder
{
    [self endRenaming];
    if (_desktop) /* (the desktop's folder is always the desktop) */
        folder = _folder;
    _folder = [folder copy];
    _search.stringValue = @"";
    self.window.title = same_file(folder, trash_folder())                                                    ? @"Trash"
                        : same_file(folder, [NSURL fileURLWithPath:NSHomeDirectory() isDirectory:YES]) ? @"Home"
                                                                                                         : shown_name(folder);
    self.window.representedURL = nil; /* (the path is at the foot) */
    _path.folder = folder;
    [self showWays];
    [self showPlace];
    _items = @[];
    [self showItems:_items selecting:nil];
    [self watch];
    [self reload];
}

- (void)go:(NSURL *)folder
{
    if (_desktop) {
        [Browser show:folder];
        return;
    }
    if ([folder.path isEqualToString:_folder.path]) {
        if (_search.stringValue.length) {
            _search.stringValue = @"";
            [self reload];
        }
        return;
    }
    [_back addObject:_folder];
    [_forward removeAllObjects];
    [self goTo:folder];
}

- (void)goBack:(id)sender
{
    if (!_back.count)
        return;
    NSURL *to = _back.lastObject, *from = _folder;
    [_back removeLastObject];
    [_forward addObject:from];
    [self goTo:to];
    _wanted = @[ from ]; /* where one was, if it's in there */
}

- (void)goForward:(id)sender
{
    if (!_forward.count)
        return;
    NSURL *to = _forward.lastObject;
    [_forward removeLastObject];
    [_back addObject:_folder];
    [self goTo:to];
}

- (void)goUp:(id)sender
{
    if (_folder.path.length <= 1)
        return;
    NSURL *from = _folder;
    [self go:from.URLByDeletingLastPathComponent];
    _wanted = @[ from ];
}

- (void)goToPlace:(NSMenuItem *)item
{
    NSURL *u = item.representedObject;
    [NSFileManager.defaultManager fileExistsAtPath:u.path] ? [self go:u] : NSBeep();
}

- (void)goToFolder:(id)sender
{
    if (_desktop) {
        [[Browser open:[NSURL fileURLWithPath:NSHomeDirectory() isDirectory:YES]] goToFolder:sender];
        return;
    }
    ask_for_folder(self.window, _folder, ^(NSURL *place) {
        if ([FileItem itemWithURL:place].folder) {
            [self go:place];
            [self focusList];
            return;
        }
        [self go:place.URLByDeletingLastPathComponent];
        if (!self->_hidden && [place.lastPathComponent hasPrefix:@"."])
            self->_hidden = YES;
        [self select:@[ place ]];
    });
}

#pragma mark Tabs

- (void)addTab:(NSURL *)folder
{
    Browser *b = [[Browser alloc] initWithFolder:folder];
    [browsers addObject:b];
    [(self.window.tabbedWindows.lastObject ?: self.window) addTabbedWindow:b.window ordered:NSWindowAbove];
    [b.window makeKeyAndOrderFront:nil];
}

- (void)newWindowForTab:(id)sender { _desktop ? (void)[Browser open:[NSURL fileURLWithPath:NSHomeDirectory() isDirectory:YES]] : [self addTab:_folder]; }

- (void)openInTab:(id)sender
{
    for (FileItem *i in self.selected)
        if (i.folder)
            _desktop ? (void)[Browser open:i.url] : [self addTab:i.url];
}

#pragma mark Watching

- (void)unwatch
{
    if (_watch)
        dispatch_source_cancel(_watch);
    _watch = nil;
    for (dispatch_source_t s in _watchToo)
        dispatch_source_cancel(s);
    _watchToo = nil;
    if (_below) {
        FSEventStreamStop(_below);
        FSEventStreamInvalidate(_below);
        FSEventStreamRelease(_below);
        _below = NULL;
    }
}

/* Which folders something has happened in: the one that is shown, or for a search any below it. (That names come and
   go in the folder itself is heard of sooner from its own watch.) */
static void
happened_below(ConstFSEventStreamRef s, void *info, size_t n, void *paths, const FSEventStreamEventFlags flags[], const FSEventStreamEventId ids[])
{
    Browser *b = (__bridge Browser *)info;
    NSString *folder = [real_path(b->_folder) stringByAppendingString:@"/"];
    if (b->_folder.path.length == 1)
        folder = @"/";
    BOOL here = NO, below = NO;
    for (NSString *p in (__bridge NSArray *)paths) {
        here = here || [p isEqualToString:folder];
        NSString *in = [p hasPrefix:folder] ? [p substringFromIndex:folder.length - 1] : @"";
        below = below || b->_hidden || ![in containsString:@"/."];
    }
    if (b->_search.stringValue.length) {
        if (below)
            [b searchAgain];
    } else if (here) {
        [b changed];
    }
}

- (void)watch
{
    [self unwatch];
    int fd = open(_folder.fileSystemRepresentation, O_EVTONLY);
    if (fd < 0)
        return;
    dispatch_source_t s = dispatch_source_create(DISPATCH_SOURCE_TYPE_VNODE, (uintptr_t)fd,
                                                 DISPATCH_VNODE_WRITE | DISPATCH_VNODE_DELETE | DISPATCH_VNODE_RENAME, dispatch_get_main_queue());
    __weak Browser *me = self;
    dispatch_source_set_event_handler(s, ^{
        if (dispatch_source_get_data(s) & (DISPATCH_VNODE_DELETE | DISPATCH_VNODE_RENAME))
            [me folderWent:fd];
        else
            [me changed];
    });
    dispatch_source_set_cancel_handler(s, ^{ close(fd); });
    dispatch_resume(s);
    _watch = s;
    /* (this is let go of before the browser is: see -unwatch) */
    FSEventStreamContext c = {.info = (__bridge void *)self};
    _below = FSEventStreamCreate(NULL, happened_below, &c, (__bridge CFArrayRef)@[ _folder.path ], kFSEventStreamEventIdSinceNow, 0.3, kFSEventStreamCreateFlagUseCFTypes);
    FSEventStreamSetDispatchQueue(_below, dispatch_get_main_queue());
    FSEventStreamStart(_below);
    if (!same_file(_folder, trash_folder()))
        return;
    NSMutableArray *more = [NSMutableArray array];
    for (NSURL *t in trash_folders()) {
        int f = same_file(t, _folder) ? -1 : open(t.fileSystemRepresentation, O_EVTONLY);
        if (f < 0)
            continue;
        dispatch_source_t w = dispatch_source_create(DISPATCH_SOURCE_TYPE_VNODE, (uintptr_t)f, DISPATCH_VNODE_WRITE, dispatch_get_main_queue());
        dispatch_source_set_event_handler(w, ^{ [me changed]; });
        dispatch_source_set_cancel_handler(w, ^{ close(f); });
        dispatch_resume(w);
        [more addObject:w];
    }
    _watchToo = more;
}

/* The folder has another place or name now, or is gone. */
- (void)folderWent:(int)fd
{
    char path[PATH_MAX];
    NSURL *to = fcntl(fd, F_GETPATH, path) == 0 ? [NSURL fileURLWithFileSystemRepresentation:path isDirectory:YES relativeToURL:nil] : nil;
    if (!to || ![NSFileManager.defaultManager fileExistsAtPath:to.path] || (is_in_trash(to) && !is_in_trash(_folder)))
        for (to = _folder.URLByDeletingLastPathComponent; to.path.length > 1 && ![NSFileManager.defaultManager fileExistsAtPath:to.path];)
            to = to.URLByDeletingLastPathComponent;
    [self goTo:to];
}

/* Something in the folder is different: looked at in a moment, as there is often more to come. */
- (void)changed
{
    if (_changing)
        return;
    _changing = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 80 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        self->_changing = NO;
        if (!self->_search.stringValue.length) /* (what was found: -searchAgain) */
            [self reload];
    });
}

/* Something is different where was searched: what is found now takes the place of what was, all at once. A second
   later, and where changes go on, not more often than takes a twentieth of the time. */
- (void)searchAgain
{
    if (_searchingAgain)
        return;
    _searchingAgain = YES;
    NSTimeInterval wait = MAX(1, _searchNext - NSProcessInfo.processInfo.systemUptime);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(wait * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        self->_searchingAgain = NO;
        NSString *text = [self->_search.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (!text.length || !self->_below)
            return;
        if (self->_searching || self->_editor)
            [self searchAgain];
        else
            [self find:text listing:++self->_listing again:YES];
    });
}

- (void)reload
{
    if (_editor) {
        _stale = YES;
        return;
    }
    NSUInteger mine = ++_listing;
    NSURL *folder = _folder;
    BOOL hidden = _hidden;
    NSString *text = [_search.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    _whereColumn.hidden = !text.length;
    /* (in a small window the name needs the room more than the kind, which its icon shows) */
    [_table tableColumnWithIdentifier:@"kind"].hidden = text.length && NSWidth(_tableFrame.frame) < 680;
    if (text.length) {
        [self find:text listing:mine again:NO];
        return;
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *e = nil;
        NSArray *items = items_in(folder, hidden, &e);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (mine != self->_listing)
                return;
            if (self->_editor) { /* a name is being typed since: its row stays until that's over */
                self->_stale = YES;
                return;
            }
            self->_trouble = items ? nil : e;
            [self showItems:[self sorted:items ?: @[]] selecting:nil];
        });
    });
}

- (void)find:(NSString *)text listing:(NSUInteger)mine again:(BOOL)again
{
    NSURL *folder = _folder;
    BOOL hidden = _hidden;
    __block BOOL first = YES;
    NSMutableArray<FileItem *> *all = [NSMutableArray array]; /* (again: shown when it's whole) */
    NSTimeInterval began = NSProcessInfo.processInfo.systemUptime;
    _searching = YES;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        search_in(folder, text, hidden, ^BOOL(NSArray<FileItem *> *found, BOOL done) {
            __block BOOL go_on = YES;
            dispatch_sync(dispatch_get_main_queue(), ^{
                go_on = mine == self->_listing;
                if (go_on && self->_editor) {
                    self->_stale = YES;
                    self->_searching = NO;
                    go_on = NO;
                }
                if (go_on && done) {
                    self->_searching = NO;
                    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
                    self->_searchNext = again ? now + 20 * (now - began) : 0;
                }
                if (go_on && again) {
                    [all addObjectsFromArray:found];
                    if (!done)
                        return;
                }
                if (!go_on || (!found.count && !first && !done))
                    return;
                self->_trouble = nil;
                [self showItems:[self sorted:again ? all : first ? found : [self->_items arrayByAddingObjectsFromArray:found]] selecting:nil];
                first = NO;
                if (!done)
                    self->_empty.stringValue = self->_items.count ? @"" : @"Searching…";
            });
            return go_on;
        });
    });
}

- (void)searchChanged:(id)sender { [self reload]; }

- (void)findFiles:(id)sender { [self.window makeFirstResponder:_search]; }

- (NSArray *)sorted:(NSArray<FileItem *> *)items
{
    NSSortDescriptor *d = _table.sortDescriptors.firstObject;
    if (_desktop) {
        NSString *by = [NSUserDefaults.standardUserDefaults stringForKey:@"DesktopSortBy"] ?: @"name";
        d = [NSSortDescriptor sortDescriptorWithKey:by ascending:![@[ @"modified", @"size" ] containsObject:by]];
    }
    NSString *key = d.key ?: @"name";
    NSInteger way = !d || d.ascending ? 1 : -1;
    return [items sortedArrayUsingComparator:^NSComparisonResult(FileItem *a, FileItem *b) {
        NSComparisonResult r = NSOrderedSame;
        if ([key isEqualToString:@"modified"])
            r = [a.modified ?: NSDate.distantPast compare:b.modified ?: NSDate.distantPast];
        else if ([key isEqualToString:@"size"])
            r = a.size < b.size ? NSOrderedAscending : a.size > b.size ? NSOrderedDescending : NSOrderedSame;
        else if ([key isEqualToString:@"kind"])
            r = [a.kind localizedStandardCompare:b.kind];
        else if ([key isEqualToString:@"where"])
            r = [a.where localizedStandardCompare:b.where];
        if (r)
            return r * way;
        r = [a.name localizedStandardCompare:b.name];
        return [key isEqualToString:@"name"] ? r * way : r;
    }];
}

#pragma mark What is shown and selected

static BOOL
same_items(NSArray<FileItem *> *a, NSArray<FileItem *> *b)
{
    if (!a.count || a.count != b.count)
        return NO;
    for (NSUInteger i = 0; i < a.count; i++)
        if (a[i].size != b[i].size || ![a[i].name isEqualToString:b[i].name] || ![a[i].url.path isEqualToString:b[i].url.path] ||
            ![a[i].kind isEqualToString:b[i].kind] || ![a[i].tags isEqualToArray:b[i].tags] || (a[i].modified != b[i].modified && ![a[i].modified isEqual:b[i].modified]))
            return NO;
    return YES;
}

/* Shows items; what was selected stays so where it's still there, unless others are to be. */
- (void)showItems:(NSArray<FileItem *> *)items selecting:(NSArray<NSURL *> *)urls
{
    NSMutableSet<NSString *> *paths = [NSMutableSet set];
    NSArray<NSURL *> *wanted = nil;
    if (_wanted && items.count) {
        wanted = _wanted;
        _wanted = nil;
    }
    for (NSURL *u in urls ?: wanted ?: [self.selected valueForKey:@"url"])
        [paths addObject:u.path];
    if (!wanted && !urls && same_items(items, _items))
        return; /* (told of a change that isn't one here: what is shown stays) */
    _items = items;
    NSMutableIndexSet *selection = [NSMutableIndexSet indexSet];
    [items enumerateObjectsUsingBlock:^(FileItem *i, NSUInteger n, BOOL *stop) {
        if ([paths containsObject:i.url.path])
            [selection addIndex:n];
    }];
    _selecting = YES;
    if (_desktop)
        _cells.names = [items valueForKeyPath:@"url.lastPathComponent"];
    if (_icons)
        [_grid reloadData];
    else
        [_table reloadData];
    _selecting = NO;
    [self showPlace];
    [self selectIndexes:selection scroll:wanted != nil || urls != nil];
    _empty.stringValue = items.count                 ? @""
                         : _trouble                  ? [NSString stringWithFormat:@"“%@” can’t be opened. %@", shown_name(_folder), _trouble.localizedFailureReason ?: @""]
                         : _search.stringValue.length ? @"Nothing found."
                         : same_file(_folder, trash_folder()) ? @"The Trash is empty."
                                                              : @"This folder is empty.";
    if (_renames && wanted) {
        _renames = NO;
        [self renameSelected:nil];
    }
}

- (void)select:(NSArray<NSURL *> *)urls
{
    _wanted = urls;
    [self reload];
    [self focusList];
}

- (void)selectIndexes:(NSIndexSet *)indexes scroll:(BOOL)scroll
{
    if (_icons) {
        NSMutableSet *paths = [NSMutableSet set];
        [indexes enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *stop) { [paths addObject:[NSIndexPath indexPathForItem:(NSInteger)i inSection:0]]; }];
        _grid.selectionIndexPaths = paths;
        if (scroll && paths.count && !_desktop) {
            [_grid layoutSubtreeIfNeeded];
            [_grid scrollToItemsAtIndexPaths:paths scrollPosition:NSCollectionViewScrollPositionNearestHorizontalEdge];
        }
    } else {
        [_table selectRowIndexes:indexes byExtendingSelection:NO];
        if (scroll && indexes.count)
            [_table scrollRowToVisible:(NSInteger)indexes.firstIndex];
    }
    [self selectionChanged];
}

- (NSIndexSet *)selectedIndexes
{
    NSIndexSet *all = _icons ? _grid.selectionIndexes : _table.selectedRowIndexes;
    return [all indexesPassingTest:^BOOL(NSUInteger i, BOOL *stop) { return i < self->_items.count; }];
}

- (NSArray<FileItem *> *)selected { return [_items objectsAtIndexes:self.selectedIndexes]; }
- (NSArray<NSURL *> *)selectedURLs { return [self.selected valueForKey:@"url"]; }

- (void)selectionChanged
{
    if (_selecting)
        return;
    NSUInteger n = self.selectedIndexes.count, all = _items.count;
    NSString *count = n ? [NSString stringWithFormat:@"%lu OF %lu SELECTED", (unsigned long)n, (unsigned long)all]
                        : [NSString stringWithFormat:@"%lu ITEM%s", (unsigned long)all, all == 1 ? "" : "S"];
    struct statfs fs;
    if (statfs(_folder.fileSystemRepresentation, &fs) == 0)
        count = [count stringByAppendingFormat:@"   %@ FREE", shown_size((long long)fs.f_bavail * fs.f_bsize).uppercaseString];
    _status.stringValue = count;
    if (QLPreviewPanel.sharedPreviewPanelExists && QLPreviewPanel.sharedPreviewPanel.visible && QLPreviewPanel.sharedPreviewPanel.dataSource == self)
        [QLPreviewPanel.sharedPreviewPanel reloadData];
}

#pragma mark The places

- (void)arrangePlaces
{
    NSArray *places = all_places();
    if ([[places valueForKey:@"name"] isEqualToArray:[_places valueForKey:@"name"] ?: @[]] && [[places valueForKey:@"url"] isEqualToArray:[_places valueForKey:@"url"]])
        return;
    _places = places;
    _selecting = YES;
    [_sidebar reloadData];
    _selecting = NO;
    [self showPlace];
}

- (void)showPlace
{
    NSString *text = _search.stringValue;
    NSUInteger row = [_places indexOfObjectPassingTest:^BOOL(Place *p, NSUInteger i, BOOL *stop) {
        return p.tag ? [text caseInsensitiveCompare:[@"tag:" stringByAppendingString:p.tag]] == NSOrderedSame : p.url && same_file(p.url, self->_folder);
    }];
    if (row != NSNotFound && !_places[row].tag && [text.lowercaseString hasPrefix:@"tag:"]) { /* the tag's row comes before the folder's */
        NSUInteger of = [_places indexOfObjectPassingTest:^BOOL(Place *p, NSUInteger i, BOOL *stop) {
            return p.tag && [text caseInsensitiveCompare:[@"tag:" stringByAppendingString:p.tag]] == NSOrderedSame;
        }];
        row = of == NSNotFound ? row : of;
    }
    if (row != NSNotFound && _sidebar.selectedRow == (NSInteger)row)
        return;
    _selecting = YES;
    if (row == NSNotFound)
        [_sidebar deselectAll:nil];
    else
        [_sidebar selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
    _selecting = NO;
}

#pragma mark Tables

- (NSInteger)numberOfRowsInTableView:(NSTableView *)t { return (NSInteger)(t == _sidebar ? _places.count : _items.count); }
- (BOOL)tableView:(NSTableView *)t isGroupRow:(NSInteger)row { return t == _sidebar && !_places[(NSUInteger)row].symbol && !_places[(NSUInteger)row].tag; }
- (BOOL)tableView:(NSTableView *)t shouldSelectRow:(NSInteger)row { return t != _sidebar || ![self tableView:t isGroupRow:row]; }
- (CGFloat)tableView:(NSTableView *)t heightOfRow:(NSInteger)row { return t == _sidebar ? 26 : 24; }

- (NSString *)tableView:(NSTableView *)t typeSelectStringForTableColumn:(NSTableColumn *)c row:(NSInteger)row
{
    return t == _sidebar ? _places[(NSUInteger)row].name : [c.identifier isEqualToString:@"name"] ? _items[(NSUInteger)row].name : nil;
}

static NSTableCellView *
cell(NSTableView *t, NSString *key, CGFloat width, CGFloat height, BOOL picture)
{
    NSTableCellView *v = [t makeViewWithIdentifier:key owner:nil];
    if (v)
        return v;
    v = [[[key isEqualToString:@"name"] ? NameCell.class : NSTableCellView.class alloc] initWithFrame:NSMakeRect(0, 0, width, height)];
    v.identifier = key;
    CGFloat x = 0;
    if (picture) {
        NSImageView *i = [[NSImageView alloc] initWithFrame:NSMakeRect(4, (height - 18) / 2, 18, 18)];
        i.imageScaling = NSImageScaleProportionallyDown;
        [i unregisterDraggedTypes];
        [v addSubview:i];
        v.imageView = i;
        x = 28;
    }
    NSTextField *f = plain_label(@"");
    f.frame = NSMakeRect(x, (height - 17) / 2, width - x, 17);
    f.autoresizingMask = NSViewWidthSizable;
    [v addSubview:f];
    v.textField = f;
    return v;
}

- (NSView *)tableView:(NSTableView *)t viewForTableColumn:(NSTableColumn *)c row:(NSInteger)row
{
    if (t == _sidebar) {
        Place *p = _places[(NSUInteger)row];
        BOOL real = p.url || p.tag;
        NSTableCellView *v = cell(t, p.leaves ? @"volume" : real ? @"place" : @"heading", 140, 26, real);
        v.textField.stringValue = real ? p.name : p.name.uppercaseString;
        if (p.tag) {
            v.imageView.image = tag_dots(@[ p.tag ]);
            v.imageView.contentTintColor = nil;
        } else if (p.url) {
            v.imageView.image = symbol(p.symbol, nil);
            v.imageView.contentTintColor = NSColor.secondaryLabelColor;
            if (p.leaves)
                [self putEjectOn:v of:p];
        } else {
            v.textField.font = technical_font(10);
            v.textField.textColor = NSColor.secondaryLabelColor;
        }
        return v;
    }
    FileItem *i = _items[(NSUInteger)row];
    NSString *key = c.identifier;
    BOOL name = [key isEqualToString:@"name"];
    NSTableCellView *v = cell(t, key, c.width, 24, name);
    if (name) {
        v.imageView.image = i.icon;
        v.textField.stringValue = i.name;
        v.textField.toolTip = i.name;
        ((NameCell *)v).tags = i.tags;
        return v;
    }
    BOOL size = [key isEqualToString:@"size"];
    v.textField.textColor = NSColor.secondaryLabelColor;
    v.textField.alignment = size ? NSTextAlignmentRight : NSTextAlignmentLeft;
    v.textField.stringValue = (size ? shown_size(i.size) : [key isEqualToString:@"modified"] ? shown_date(i.modified) : [key isEqualToString:@"kind"] ? i.kind : i.inText ? [NSString stringWithFormat:@"%@, in its text", i.where] : i.where) ?: @"";
    return v;
}

- (void)tableViewSelectionDidChange:(NSNotification *)n
{
    if (_selecting)
        return;
    if (n.object == _table) {
        [self selectionChanged];
        return;
    }
    NSInteger row = _sidebar.selectedRow;
    if (row < 0)
        return;
    Place *p = _places[(NSUInteger)row];
    if (p.tag)
        [self goToTag:p.tag];
    else if (p.url)
        [self go:p.url];
}

/* All that has a tag: a search from the home down. */
- (void)goToTag:(NSString *)tag
{
    NSURL *home = [NSURL fileURLWithPath:NSHomeDirectory() isDirectory:YES];
    if (!same_file(home, _folder)) {
        [_back addObject:_folder];
        [_forward removeAllObjects];
        [self goTo:home];
    }
    _search.stringValue = [@"tag:" stringByAppendingString:tag];
    [self reload];
}

- (NSMenu *)menuOfPlace:(NSInteger)row
{
    Place *p = row >= 0 && row < (NSInteger)_places.count ? _places[(NSUInteger)row] : nil;
    if (!p.url && !p.tag)
        return nil;
    NSMenu *m = [[NSMenu alloc] initWithTitle:@""];
    void (^add)(NSString *, SEL, id) = ^(NSString *title, SEL action, id what) {
        NSMenuItem *i = [m addItemWithTitle:title action:action keyEquivalent:@""];
        i.target = self;
        i.representedObject = what;
    };
    if (p.tag) {
        add(@"Remove from Places", @selector(forgetTag:), p.tag);
        return m;
    }
    add(@"Open in New Tab", @selector(openPlaceInTab:), p.url);
    add(@"Open in New Window", @selector(openPlaceApart:), p.url);
    if (p.leaves)
        add([NSString stringWithFormat:@"Eject “%@”", p.name], @selector(ejectVolume:), p.url);
    if (same_file(p.url, trash_folder()))
        add(@"Empty Trash…", @selector(emptyTrash:), nil);
    return m;
}

- (void)openPlaceInTab:(NSMenuItem *)i { [self addTab:i.representedObject]; }
- (void)openPlaceApart:(NSMenuItem *)i { [Browser open:i.representedObject]; }
- (void)forgetTag:(NSMenuItem *)i
{
    forget_tag(i.representedObject); /* (what has it keeps it) */
    for (Browser *b in browsers)
        [b arrangePlaces];
}

#pragma mark Volumes

- (void)putEjectOn:(NSTableCellView *)v of:(Place *)p
{
    EjectButton *b = nil;
    for (NSView *x in v.subviews)
        if ([x isKindOfClass:EjectButton.class])
            b = (EjectButton *)x;
    if (!b) {
        b = [[EjectButton alloc] initWithFrame:NSMakeRect(NSWidth(v.bounds) - 22, 3, 20, 20)];
        b.autoresizingMask = NSViewMinXMargin;
        b.bordered = NO;
        b.contentTintColor = NSColor.secondaryLabelColor;
        b.target = self;
        b.action = @selector(ejectVolume:);
        [v addSubview:b];
        NSRect f = v.textField.frame;
        f.size.width -= 24;
        v.textField.frame = f;
    }
    b.image = symbol(@"eject", [NSString stringWithFormat:@"Eject “%@”", p.name]);
    b.toolTip = [NSString stringWithFormat:@"Eject “%@”", p.name];
    [b setAccessibilityLabel:b.toolTip];
    b.representedObject = p.url;
}

/* The volume chosen in the list, or the one that is shown. */
- (NSURL *)volumeHere
{
    NSArray<FileItem *> *s = self.selected;
    NSURL *v = s.count == 1 && is_volume(s[0].url) ? s[0].url : volume_of(_folder);
    return v && is_volume(v) ? v : nil;
}

- (void)ejectHere:(id)sender
{
    NSURL *v = [self volumeHere];
    if (v)
        [self eject:v];
}

- (void)ejectVolume:(id)sender { [self eject:[sender representedObject]]; }

- (void)eject:(NSURL *)volume
{
    NSString *name = shown_name(volume);
    /* (a copy to or from it is seen to by the kernel: it's busy) */
    for (Browser *b in browsers.copy)
        if (same_file(volume_of(b->_folder), volume))
            [b goTo:[NSURL fileURLWithPath:NSHomeDirectory() isDirectory:YES]];
    if (QLPreviewPanel.sharedPreviewPanelExists)
        [QLPreviewPanel.sharedPreviewPanel orderOut:nil];
    [NSFileManager.defaultManager unmountVolumeAtURL:volume options:NSFileManagerUnmountAllPartitionsAndEjectDisk | NSFileManagerUnmountWithoutUI
                                   completionHandler:^(NSError *e) {
        dispatch_async(dispatch_get_main_queue(), ^{
            for (Browser *b in browsers)
                [b arrangePlaces];
            if (!e)
                return;
            pid_t pid = [e.userInfo[NSFileManagerUnmountDissentingProcessIdentifierErrorKey] intValue];
            NSString *who = pid ? [NSRunningApplication runningApplicationWithProcessIdentifier:pid].localizedName : nil;
            [self say:[NSString stringWithFormat:@"“%@” can’t be ejected.", name]
                 more:who                                       ? [NSString stringWithFormat:@"“%@” is using it.", who]
                      : e.code == NSFileManagerUnmountBusyError ? @"Something on it is still open."
                                                                : e.localizedFailureReason ?: e.localizedDescription];
        });
    }];
}

- (void)tableView:(NSTableView *)t sortDescriptorsDidChange:(NSArray *)old
{
    if (t != _table)
        return;
    NSSortDescriptor *d = t.sortDescriptors.firstObject;
    [NSUserDefaults.standardUserDefaults setObject:d.key forKey:@"SortBy"];
    [NSUserDefaults.standardUserDefaults setBool:d.ascending forKey:@"SortAscending"];
    [self showItems:[self sorted:_items] selecting:[self selectedURLs]];
}

- (id<NSPasteboardWriting>)tableView:(NSTableView *)t pasteboardWriterForRow:(NSInteger)row
{
    return t == _table ? _items[(NSUInteger)row].url : nil;
}

/* Where a drop on a row goes: into it if it's a folder, or else into the folder shown. */
- (NSURL *)folderAt:(NSInteger)index
{
    FileItem *i = index >= 0 && index < (NSInteger)_items.count ? _items[(NSUInteger)index] : nil;
    return i.folder ? i.url : _folder;
}

- (NSDragOperation)tableView:(NSTableView *)t validateDrop:(id<NSDraggingInfo>)info proposedRow:(NSInteger)row
       proposedDropOperation:(NSTableViewDropOperation)op
{
    row = [t rowAtPoint:[t convertPoint:info.draggingLocation fromView:nil]];
    if (t == _sidebar) {
        if (row < 0 || [self tableView:t isGroupRow:row])
            return NSDragOperationNone;
        if (_places[(NSUInteger)row].tag) { /* they are given it, and stay where they are */
            [t setDropRow:row dropOperation:NSTableViewDropOn];
            NSDragOperation may = info.draggingSourceOperationMask;
            return !files_on(info.draggingPasteboard).count ? NSDragOperationNone : may & NSDragOperationGeneric ? NSDragOperationGeneric : may & NSDragOperationCopy;
        }
        [t setDropRow:row dropOperation:NSTableViewDropOn];
        return drop_operation(info, _places[(NSUInteger)row].url);
    }
    NSURL *to = [self folderAt:row];
    NSDragOperation would = drop_operation(info, to);
    if (to != _folder && would == NSDragOperationNone && !same_file(to, _folder))
        return NSDragOperationNone;
    [t setDropRow:to == _folder ? -1 : row dropOperation:NSTableViewDropOn];
    return would;
}

- (BOOL)tableView:(NSTableView *)t acceptDrop:(id<NSDraggingInfo>)info row:(NSInteger)row dropOperation:(NSTableViewDropOperation)op
{
    NSString *tag = t == _sidebar ? _places[(NSUInteger)row].tag : nil;
    if (tag) {
        NSMutableArray *items = [NSMutableArray array];
        for (NSURL *u in files_on(info.draggingPasteboard))
            [items addObject:[FileItem itemWithURL:u]];
        [self setTags:^NSArray *(FileItem *i) { return has_tag(i.tags, tag) ? i.tags : [i.tags arrayByAddingObject:tag]; } of:items];
        return YES;
    }
    return [self drop:info into:t == _sidebar ? _places[(NSUInteger)row].url : [self folderAt:row]];
}

#pragma mark Icons

- (NSInteger)collectionView:(NSCollectionView *)c numberOfItemsInSection:(NSInteger)s { return (NSInteger)_items.count; }

- (NSCollectionViewItem *)collectionView:(NSCollectionView *)c itemForRepresentedObjectAtIndexPath:(NSIndexPath *)p
{
    GridItem *g = [c makeItemWithIdentifier:@"item" forIndexPath:p];
    (void)g.view;
    g.item = _items[(NSUInteger)p.item];
    return g;
}

- (void)collectionView:(NSCollectionView *)c didSelectItemsAtIndexPaths:(NSSet *)paths { [self selectionChanged]; }
- (void)collectionView:(NSCollectionView *)c didDeselectItemsAtIndexPaths:(NSSet *)paths { [self selectionChanged]; }
- (BOOL)collectionView:(NSCollectionView *)c canDragItemsAtIndexPaths:(NSSet *)paths withEvent:(NSEvent *)e { return !_editor; }
- (id<NSPasteboardWriting>)collectionView:(NSCollectionView *)c pasteboardWriterForItemAtIndexPath:(NSIndexPath *)p { return _items[(NSUInteger)p.item].url; }

- (NSDragOperation)collectionView:(NSCollectionView *)c validateDrop:(id<NSDraggingInfo>)info
                proposedIndexPath:(NSIndexPath *__autoreleasing *)path dropOperation:(NSCollectionViewDropOperation *)op
{
    NSIndexPath *at = [c indexPathForItemAtPoint:[c convertPoint:info.draggingLocation fromView:nil]];
    if ([self stays:info at:at]) {
        *op = NSCollectionViewDropOn;
        *path = [NSIndexPath indexPathForItem:(NSInteger)_items.count inSection:0];
        return info.draggingSourceOperationMask & NSDragOperationMove ? NSDragOperationMove : NSDragOperationGeneric;
    }
    NSURL *to = [self folderAt:at ? at.item : -1];
    *op = NSCollectionViewDropOn;
    *path = to == _folder ? [NSIndexPath indexPathForItem:(NSInteger)_items.count inSection:0] : at;
    return drop_operation(info, to);
}

- (BOOL)collectionView:(NSCollectionView *)c acceptDrop:(id<NSDraggingInfo>)info indexPath:(NSIndexPath *)path
         dropOperation:(NSCollectionViewDropOperation)op
{
    NSPoint p = [c convertPoint:info.draggingLocation fromView:nil];
    if ([self stays:info at:[c indexPathForItemAtPoint:p]]) {
        [_cells move:self.selectedIndexes held:_grid.held to:p];
        return YES;
    }
    return [self drop:info into:[self folderAt:path.item]];
}

/* On the desktop, its own items dropped beside the others only stand elsewhere then. */
- (BOOL)stays:(id<NSDraggingInfo>)info at:(NSIndexPath *)at
{
    if (!_desktop || info.draggingSource != _grid || !(info.draggingSourceOperationMask & (NSDragOperationMove | NSDragOperationGeneric)))
        return NO;
    return !at || !_items[(NSUInteger)at.item].folder || [self.selectedIndexes containsIndex:(NSUInteger)at.item];
}

#pragma mark Doing things

- (void)say:(NSString *)what more:(NSString *)more
{
    NSAlert *a = [NSAlert new];
    a.messageText = what;
    a.informativeText = more ?: @"";
    [self show:a then:nil];
}

/* Starts work, shows it when it takes a while, and says what didn't go. */
- (void)run:(Work *)work then:(void (^)(Work *))then
{
    [_works addObject:work];
    __weak Work *w = work;
    work.ask = ^(NSURL *item, NSURL *taken, void (^reply)(WorkChoice, BOOL)) { [self askAbout:item taken:taken reply:reply]; };
    work.progress = ^{
        if (w == self->_works.firstObject)
            [self->_workLine refresh];
    };
    work.finished = ^{
        Work *done = w;
        [self->_works removeObject:done];
        [self showWork];
        then(done);
        if (done.errors.count == 1) {
            [self say:done.errors[0].localizedDescription more:nil];
        } else if (done.errors.count) {
            NSArray *some = [[done.errors valueForKey:@"localizedDescription"] subarrayWithRange:NSMakeRange(0, MIN(5, done.errors.count))];
            [self say:[NSString stringWithFormat:@"%lu items couldn’t be done.", (unsigned long)done.errors.count] more:[some componentsJoinedByString:@"\n"]];
        }
    };
    [work start];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 300 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ [self showWork]; });
}

- (void)showWork
{
    Work *w = _works.firstObject;
    BOOL show = w != nil;
    if (_desktop) {
        if (show && !_workPanel) {
            _workPanel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 520, WORK) styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
            _workPanel.title = @"Desktop";
            _workPanel.releasedWhenClosed = NO;
            _workLine = [[WorkLine alloc] initWithFrame:NSMakeRect(0, 0, 520, WORK)];
            _workPanel.contentView = _workLine;
            [_workPanel center];
        }
        _workLine.work = w;
        [_workLine refresh];
        if (show && !_workPanel.visible)
            [_workPanel orderFront:nil];
        else if (!show)
            [_workPanel orderOut:nil];
        return;
    }
    _workLine.work = w;
    if (show)
        [_workLine refresh];
    if (show == !_workLine.hidden)
        return;
    _workLine.hidden = !show;
    NSRect r = NSMakeRect(0, FOOT, NSWidth(_main.bounds), NSHeight(_main.bounds) - FOOT);
    if (show) {
        r.origin.y += WORK;
        r.size.height -= WORK;
    }
    _tableFrame.frame = _gridFrame.frame = r;
}

- (void)askAbout:(NSURL *)item taken:(NSURL *)taken reply:(void (^)(WorkChoice, BOOL))reply
{
    NSAlert *a = [NSAlert new];
    a.messageText = [NSString stringWithFormat:@"“%@” is there already.", shown_name(taken)];
    FileItem *new = [FileItem itemWithURL:item], *old = [FileItem itemWithURL:taken];
    a.informativeText = [NSString stringWithFormat:@"Changed in “%@”: %@.\nThe new one: %@.\nIf it is replaced, the old one goes to the Trash.",
                                                   old.where, shown_date(old.modified), shown_date(new.modified)];
    [a addButtonWithTitle:@"Keep Both"];
    [a addButtonWithTitle:@"Replace"];
    [a addButtonWithTitle:@"Skip"];
    [a addButtonWithTitle:@"Stop"].keyEquivalent = @"\033";
    a.showsSuppressionButton = YES;
    a.suppressionButton.title = @"Do the same for all";
    void (^answer)(NSModalResponse) = ^(NSModalResponse r) {
        static const WorkChoice choices[] = {WorkKeepBoth, WorkReplace, WorkSkip, WorkStop};
        NSInteger i = r - NSAlertFirstButtonReturn;
        reply(i >= 0 && i < 4 ? choices[i] : WorkStop, a.suppressionButton.state == NSControlStateValueOn);
    };
    [self show:a then:answer];
}

static NSString *
of_what(NSString *verb, NSArray<NSURL *> *items)
{
    return items.count == 1 ? [NSString stringWithFormat:@"%@ “%@”", verb, shown_name(items[0])]
                            : [NSString stringWithFormat:@"%@ %lu Items", verb, (unsigned long)items.count];
}

- (void)put:(NSArray<NSURL *> *)files into:(NSURL *)folder kind:(WorkKind)kind
{
    if (!files.count)
        return;
    NSString *verb = kind == WorkCopy ? @"Copy of" : kind == WorkMove ? @"Move of" : @"Trashing of";
    [self run:[Work kind:kind items:files to:folder] then:^(Work *w) {
        [History.shared did:of_what(verb, files) changes:w.done];
        if (kind != WorkTrash && w.results.count && same_file(folder, self->_folder))
            self->_wanted = w.results;
        [self changed];
    }];
}

- (BOOL)drop:(id<NSDraggingInfo>)info into:(NSURL *)folder
{
    NSDragOperation op = drop_operation(info, folder);
    if (op == NSDragOperationNone)
        return NO;
    [self put:files_on(info.draggingPasteboard) into:folder
         kind:same_file(folder, trash_folder()) ? WorkTrash : op == NSDragOperationCopy ? WorkCopy : WorkMove];
    return YES;
}

- (void)undo:(id)sender { [self turn:[History.shared undoWork]]; }
- (void)redo:(id)sender { [self turn:[History.shared redoWork]]; }

- (void)turn:(Work *)work
{
    if (work)
        [self run:work then:^(Work *w) {
            [History.shared settle:w];
            self->_wanted = w.results.count ? w.results : nil;
            if (w.done.firstObject.is)
                [self tagged];
            [self changed];
        }];
}

- (void)copy:(id)sender
{
    NSPasteboard *pb = NSPasteboard.generalPasteboard;
    if (!self.selectedIndexes.count)
        return;
    [pb clearContents];
    [pb writeObjects:self.selectedURLs];
}

- (void)paste:(id)sender { [self put:files_on(NSPasteboard.generalPasteboard) into:_folder kind:WorkCopy]; }
- (void)moveHere:(id)sender { [self put:files_on(NSPasteboard.generalPasteboard) into:_folder kind:WorkMove]; }

- (void)duplicateSelected:(id)sender
{
    /* (found ones each next to where they are) */
    NSMutableDictionary<NSURL *, NSMutableArray *> *by = [NSMutableDictionary dictionary];
    for (NSURL *u in self.selectedURLs) {
        NSURL *in = u.URLByDeletingLastPathComponent;
        by[in] = by[in] ?: [NSMutableArray array];
        [by[in] addObject:u];
    }
    for (NSURL *in in by)
        [self put:by[in] into:in kind:WorkCopy];
}

- (void)newFolder:(id)sender
{
    NSError *e = nil;
    [self endRenaming];
    if (_search.stringValue.length)
        _search.stringValue = @"";
    Change *c = new_folder(_folder, &e);
    if (!c) {
        [self say:@"A folder can’t be made here." more:e.localizedFailureReason];
        return;
    }
    [History.shared did:@"New Folder" changes:@[ c ]];
    _renames = YES;
    [self select:@[ c.to ]];
}

- (void)trashSelected:(id)sender
{
    NSIndexSet *s = self.selectedIndexes;
    if (!s.count)
        return;
    if (is_in_trash(_items[s.firstIndex].url)) { /* the same keys put back, as on macOS */
        [self putBack:sender];
        return;
    }
    NSUInteger next = s.lastIndex + 1;
    if (next >= _items.count)
        next = s.firstIndex > 0 ? s.firstIndex - 1 : NSNotFound;
    NSArray *files = self.selectedURLs;
    if (next != NSNotFound) /* (so that the keyboard stays where it was) */
        _wanted = @[ _items[next].url ];
    [self put:files into:nil kind:WorkTrash];
}

- (void)putBack:(id)sender
{
    NSMutableArray *moves = [NSMutableArray array];
    for (NSURL *u in self.selectedURLs) {
        NSURL *to = put_back_place(u);
        if (!to)
            continue;
        [NSFileManager.defaultManager createDirectoryAtURL:to.URLByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:NULL];
        [moves addObject:[Change from:u to:to]];
    }
    if (moves.count)
        [self run:[Work moves:moves] then:^(Work *w) {
            [History.shared did:@"Put Back" changes:w.done];
            [self changed];
        }];
}

- (void)emptyTrash:(id)sender
{
    NSArray *items = trash_items();
    NSAlert *a = [NSAlert new];
    a.messageText = [NSString stringWithFormat:@"Empty the Trash? It has %lu item%s in it.", (unsigned long)items.count, items.count == 1 ? "" : "s"];
    a.informativeText = @"They will be gone for good: this can’t be undone.";
    [a addButtonWithTitle:@"Empty Trash"].hasDestructiveAction = YES;
    [a addButtonWithTitle:@"Cancel"].keyEquivalent = @"\033";
    [self show:a then:^(NSModalResponse r) {
        if (r != NSAlertFirstButtonReturn)
            return;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSMutableArray<NSError *> *errors = [NSMutableArray array];
            for (NSURL *u in items) { /* (just those that were counted) */
                NSError *e = nil;
                if (![NSFileManager.defaultManager removeItemAtURL:u error:&e] && e)
                    [errors addObject:e];
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                [self changed];
                if (errors.count)
                    [self say:@"Some things in the Trash couldn’t be removed." more:errors[0].localizedDescription];
            });
        });
    }];
}

#pragma mark Opening

- (void)openClicked:(id)sender
{
    if (_table.clickedRow >= 0)
        [self openSelected:sender];
}

- (void)openSelected:(id)sender
{
    NSArray<FileItem *> *items = self.selected;
    BOOL apart = NSEvent.modifierFlags & NSEventModifierFlagCommand && ![sender isKindOfClass:NSMenuItem.class];
    if (items.count == 1 && items[0].folder && !apart && !_desktop) {
        [self go:items[0].url];
        return;
    }
    for (FileItem *i in items)
        if (i.folder)
            [Browser open:i.url];
        else
            [self openFile:i.url with:nil];
}

- (void)openApart:(id)sender
{
    for (FileItem *i in self.selected)
        if (i.folder)
            [Browser open:i.url];
}

- (void)openFile:(NSURL *)file with:(NSURL *)app
{
    NSWorkspace *ws = NSWorkspace.sharedWorkspace;
    NSWorkspaceOpenConfiguration *how = [NSWorkspaceOpenConfiguration configuration];
    void (^done)(NSRunningApplication *, NSError *) = ^(NSRunningApplication *a, NSError *e) {
        if (!a)
            dispatch_async(dispatch_get_main_queue(), ^{
                [self say:[NSString stringWithFormat:@"“%@” can’t be opened.", shown_name(file)] more:e.localizedDescription];
            });
    };
    if (app)
        [ws openURLs:@[ file ] withApplicationAtURL:app configuration:how completionHandler:done];
    else
        [ws openURL:file configuration:how completionHandler:done];
}

- (void)openWith:(NSMenuItem *)item
{
    for (NSURL *u in self.selectedURLs)
        [self openFile:u with:item.representedObject];
}

- (void)openWithOther:(id)sender
{
    NSArray<NSURL *> *files = self.selectedURLs;
    NSOpenPanel *p = [NSOpenPanel openPanel];
    p.directoryURL = [NSURL fileURLWithPath:@"/Applications" isDirectory:YES];
    p.allowedContentTypes = @[ UTTypeApplicationBundle ];
    p.prompt = @"Open";
    void (^chosen)(NSModalResponse) = ^(NSModalResponse r) {
        if (r == NSModalResponseOK && p.URL)
            for (NSURL *u in files)
                [self openFile:u with:p.URL];
    };
    if (_desktop)
        chosen([p runModal]);
    else
        [p beginSheetModalForWindow:self.window completionHandler:chosen];
}

#pragma mark Tags

- (void)setTags:(NSArray<NSString *> * (^)(FileItem *))tags of:(NSArray<FileItem *> *)items
{
    NSMutableArray *changes = [NSMutableArray array];
    for (FileItem *i in items) {
        NSArray *is = tags(i);
        if (![is isEqualToArray:i.tags])
            [changes addObject:[Change tagsOf:i.url from:i.tags to:is]];
    }
    if (changes.count)
        [self run:[Work moves:changes] then:^(Work *w) {
            [History.shared did:@"Tags" changes:w.done];
            [self tagged];
        }];
}

- (void)tagged
{
    [NSNotificationCenter.defaultCenter postNotificationName:TagsChanged object:nil];
    for (Browser *b in browsers)
        [b arrangePlaces];
    if (!_desktop)
        [self reload];
}

/* Given to all that are selected, or, when all have it, taken from them. */
- (void)toggleTag:(NSMenuItem *)item
{
    NSString *tag = item.representedObject;
    NSArray<FileItem *> *items = self.selected;
    BOOL all = item.state == NSControlStateValueOn;
    [self setTags:^NSArray *(FileItem *i) {
        NSMutableArray *tags = [NSMutableArray array];
        for (NSString *t in i.tags)
            if ([t localizedCaseInsensitiveCompare:tag] != NSOrderedSame)
                [tags addObject:t];
        if (!all)
            [tags addObject:tag];
        return tags;
    } of:items];
}

- (void)editTags:(id)sender
{
    NSArray<FileItem *> *items = self.selected;
    if (!items.count)
        return;
    if (_desktop) {
        [self infoSelected:sender];
        return;
    }
    NSMutableArray *shared = [NSMutableArray array]; /* what all have; what only some have stays with them */
    for (NSString *t in items[0].tags) {
        BOOL all = YES;
        for (FileItem *i in items)
            all &= has_tag(i.tags, t);
        if (all)
            [shared addObject:t];
    }
    ask_for_tags(self.window, shared, ^(NSArray<NSString *> *typed) {
        [self setTags:^NSArray *(FileItem *i) {
            NSMutableArray *tags = [typed mutableCopy];
            for (NSString *t in i.tags)
                if (!has_tag(shared, t) && !has_tag(tags, t))
                    [tags addObject:t];
            return tags;
        } of:items];
    });
}

void
fill_tag_menu(NSMenu *m)
{
    [m removeAllItems];
    for (NSString *t in known_tags()) {
        NSMenuItem *i = [m addItemWithTitle:t action:@selector(toggleTag:) keyEquivalent:@""];
        i.representedObject = t;
        i.image = tag_dots(@[ t ]);
    }
    [m addItem:NSMenuItem.separatorItem];
    [m addItemWithTitle:@"Edit Tags…" action:@selector(editTags:) keyEquivalent:@""];
}

- (void)infoSelected:(id)sender
{
    NSArray<NSURL *> *urls = self.selectedURLs;
    for (NSURL *u in urls.count ? urls : @[ _folder ])
        show_info(u);
}

#pragma mark Renaming

- (void)renameSelected:(id)sender
{
    NSIndexSet *s = self.selectedIndexes;
    if (s.count != 1 || _editor)
        return;
    NSUInteger i = s.firstIndex;
    NSTextField *f;
    if (_icons) {
        NSIndexPath *p = [NSIndexPath indexPathForItem:(NSInteger)i inSection:0];
        [_grid layoutSubtreeIfNeeded];
        if (!_desktop)
            [_grid scrollToItemsAtIndexPaths:[NSSet setWithObject:p] scrollPosition:NSCollectionViewScrollPositionNearestHorizontalEdge];
        f = ((GridItem *)[_grid itemAtIndexPath:p]).nameField;
    } else {
        [_table scrollRowToVisible:(NSInteger)i];
        f = ((NSTableCellView *)[_table viewAtColumn:[_table columnWithIdentifier:@"name"] row:(NSInteger)i makeIfNecessary:YES]).textField;
    }
    if (!f)
        return;
    _editor = f;
    _edited = _items[i].url;
    f.editable = YES;
    f.drawsBackground = YES;
    f.backgroundColor = NSColor.textBackgroundColor;
    f.delegate = self;
    [self.window makeFirstResponder:f];
    /* the name without its extension, as that mostly stays */
    NSString *name = f.stringValue, *stem = _items[i].folder ? name : name.stringByDeletingPathExtension;
    f.currentEditor.selectedRange = NSMakeRange(0, stem.length ?: name.length);
}

- (BOOL)control:(NSControl *)c textView:(NSTextView *)t doCommandBySelector:(SEL)command
{
    if (c == _search) {
        if (command == @selector(cancelOperation:) && _search.stringValue.length) {
            _search.stringValue = @"";
            [self reload];
            [self focusList];
            return YES;
        }
        if (command == @selector(insertNewline:) || command == @selector(moveDown:)) {
            if (!self.selectedIndexes.count && _items.count)
                [self selectIndexes:[NSIndexSet indexSetWithIndex:0] scroll:YES];
            [self focusList];
            return YES;
        }
        return NO;
    }
    if (c != _editor || command != @selector(cancelOperation:))
        return NO;
    c.stringValue = shown_name(_edited);
    [c abortEditing];
    [self renamed:nil];
    return YES;
}

- (void)controlTextDidEndEditing:(NSNotification *)n
{
    if (n.object == _editor)
        [self renamed:_editor.stringValue];
}

- (void)endRenaming
{
    if (_editor)
        [self.window makeFirstResponder:_icons ? _grid : _table];
}

- (void)renamed:(NSString *)name
{
    NSTextField *f = _editor;
    NSURL *item = _edited;
    if (!f)
        return;
    _editor = nil;
    _edited = nil;
    f.editable = NO;
    f.selectable = NO;
    f.drawsBackground = NO;
    f.delegate = nil;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.window.firstResponder == self.window)
            [self focusList];
    });
    NSString *old = shown_name(item);
    if (!name.length || [name isEqualToString:old]) {
        f.stringValue = old;
    } else {
        NSError *e = nil;
        Change *c = rename_item(item, name, &e);
        if (c) {
            [History.shared did:@"Rename" changes:@[ c ]];
            [_cells renamed:c.from.lastPathComponent to:c.to.lastPathComponent];
            _wanted = @[ c.to ];
            _stale = YES;
        } else {
            f.stringValue = old;
            [self say:e.localizedDescription more:nil];
        }
    }
    if (_stale) {
        _stale = NO;
        [self reload];
    }
}

#pragma mark Quick Look

- (void)previewSelected:(id)sender
{
    QLPreviewPanel *p = QLPreviewPanel.sharedPreviewPanel;
    if (p.visible)
        [p orderOut:nil];
    else if (self.selectedIndexes.count)
        [p makeKeyAndOrderFront:nil];
}

- (BOOL)acceptsPreviewPanelControl:(QLPreviewPanel *)p { return YES; }
- (void)beginPreviewPanelControl:(QLPreviewPanel *)p
{
    p.dataSource = self;
    p.delegate = self;
}
- (void)endPreviewPanelControl:(QLPreviewPanel *)p {}
- (NSInteger)numberOfPreviewItemsInPreviewPanel:(QLPreviewPanel *)p { return (NSInteger)self.selectedIndexes.count; }

- (id<QLPreviewItem>)previewPanel:(QLPreviewPanel *)p previewItemAtIndex:(NSInteger)i
{
    NSArray<NSURL *> *urls = self.selectedURLs;
    return i >= 0 && i < (NSInteger)urls.count ? urls[(NSUInteger)i] : nil;
}

/* The arrows go on choosing in the window, and the panel follows. */
- (BOOL)previewPanel:(QLPreviewPanel *)p handleEvent:(NSEvent *)e
{
    if (e.type != NSEventTypeKeyDown || e.keyCode < 123 || e.keyCode > 126 || self.selectedIndexes.count != 1)
        return NO;
    [_icons ? _grid : _table keyDown:e];
    return YES;
}

#pragma mark Menus

- (NSMenu *)openWithMenu
{
    NSMenu *m = [[NSMenu alloc] initWithTitle:@"Open With"];
    NSArray<FileItem *> *items = self.selected;
    if (items.count != 1 || items[0].app)
        return m;
    for (NSURL *app in [NSWorkspace.sharedWorkspace URLsForApplicationsToOpenURL:items[0].url]) {
        NSMenuItem *i = [m addItemWithTitle:shown_name(app) action:@selector(openWith:) keyEquivalent:@""];
        i.representedObject = app;
        NSImage *icon = [[NSWorkspace.sharedWorkspace iconForFile:app.path] copy];
        icon.size = NSMakeSize(16, 16);
        i.image = icon;
    }
    if (m.numberOfItems)
        [m addItem:NSMenuItem.separatorItem];
    [m addItemWithTitle:@"Other App…" action:@selector(openWithOther:) keyEquivalent:@""];
    return m;
}

- (NSMenu *)menuForItem:(NSInteger)index
{
    [self endRenaming];
    if (index >= 0 && ![self.selectedIndexes containsIndex:(NSUInteger)index])
        [self selectIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)index] scroll:NO];
    else if (index < 0)
        [self selectIndexes:[NSIndexSet indexSet] scroll:NO];
    [self focusList];
    NSMenu *m = [[NSMenu alloc] initWithTitle:@""];
    void (^add)(NSString *, SEL) = ^(NSString *title, SEL action) { [m addItemWithTitle:title action:action keyEquivalent:@""]; };
    BOOL trash = is_in_trash(index >= 0 ? _items[(NSUInteger)index].url : [_folder URLByAppendingPathComponent:@"-"]);
    if (index < 0) {
        if (trash) {
            add(@"Empty Trash…", @selector(emptyTrash:));
        } else {
            add(@"New Folder", @selector(newFolder:));
            add(@"Paste", @selector(paste:));
            if (_desktop) {
                NSMenu *sort = [[NSMenu alloc] initWithTitle:@"Arrange By"];
                for (NSArray *s in @[ @[ @"Name", @"name" ], @[ @"Modified", @"modified" ], @[ @"Size", @"size" ], @[ @"Kind", @"kind" ] ])
                    [sort addItemWithTitle:s[0] action:@selector(sortBy:) keyEquivalent:@""].representedObject = s[1];
                [m addItemWithTitle:@"Arrange By" action:nil keyEquivalent:@""].submenu = sort;
            }
        }
        add(@"Get Info", @selector(infoSelected:));
        return m;
    }
    add(@"Open", @selector(openSelected:));
    FileItem *one = self.selectedIndexes.count == 1 ? self.selected[0] : nil;
    if (one.folder) {
        if (!_desktop) {
            add(@"Open in New Tab", @selector(openInTab:));
            add(@"Open in New Window", @selector(openApart:));
        }
    } else if (one) {
        NSMenu *with = [self openWithMenu];
        if (with.numberOfItems)
            [m addItemWithTitle:@"Open With" action:nil keyEquivalent:@""].submenu = with;
    }
    add(@"Quick Look", @selector(previewSelected:));
    add(@"Get Info", @selector(infoSelected:));
    [m addItem:NSMenuItem.separatorItem];
    add(@"Rename", @selector(renameSelected:));
    add(@"Duplicate", @selector(duplicateSelected:));
    add(@"Copy", @selector(copy:));
    NSMenu *tags = [[NSMenu alloc] initWithTitle:@"Tags"];
    fill_tag_menu(tags);
    [m addItemWithTitle:@"Tags" action:nil keyEquivalent:@""].submenu = tags;
    [m addItem:NSMenuItem.separatorItem];
    add(trash ? @"Put Back" : @"Move to Trash", trash ? @selector(putBack:) : @selector(trashSelected:));
    return m;
}

- (BOOL)validateMenuItem:(NSMenuItem *)item
{
    SEL a = item.action;
    NSArray<FileItem *> *s = self.selected;
    BOOL writable = access(_folder.fileSystemRepresentation, W_OK) == 0;
    if (a == @selector(undo:) || a == @selector(redo:)) {
        NSString *verb = a == @selector(undo:) ? @"Undo" : @"Redo", *name = a == @selector(undo:) ? History.shared.undoName : History.shared.redoName;
        item.title = name ? [NSString stringWithFormat:@"%@ %@", verb, name] : verb;
        return name != nil;
    }
    if (_desktop && (a == @selector(viewAsIcons:) || a == @selector(viewAsList:) || a == @selector(goUp:) || a == @selector(findFiles:) || a == @selector(toggleHidden:)))
        return NO;
    if (a == @selector(ejectHere:)) {
        NSURL *v = [self volumeHere];
        item.title = v ? [NSString stringWithFormat:@"Eject “%@”", shown_name(v)] : @"Eject";
        return v != nil;
    }
    if (a == @selector(viewAsIcons:) || a == @selector(viewAsList:))
        item.state = _icons == (a == @selector(viewAsIcons:)) ? NSControlStateValueOn : NSControlStateValueOff;
    if (a == @selector(toggleHidden:))
        item.state = _hidden ? NSControlStateValueOn : NSControlStateValueOff;
    if (a == @selector(sortBy:))
        item.state = !_desktop && [_table.sortDescriptors.firstObject.key isEqualToString:item.representedObject] ? NSControlStateValueOn : NSControlStateValueOff;
    if (a == @selector(toggleTag:)) {
        NSUInteger have = 0;
        for (FileItem *i in s)
            have += has_tag(i.tags, item.representedObject);
        item.state = !have ? NSControlStateValueOff : have == s.count ? NSControlStateValueOn : NSControlStateValueMixed;
    }
    if (a == @selector(goBack:))
        return _back.count > 0;
    if (a == @selector(goForward:))
        return _forward.count > 0;
    if (a == @selector(goUp:))
        return _folder.path.length > 1;
    if (a == @selector(newFolder:))
        return writable && !same_file(_folder, trash_folder());
    if (a == @selector(paste:) || a == @selector(moveHere:))
        return writable && files_on(NSPasteboard.generalPasteboard).count > 0;
    if (a == @selector(renameSelected:))
        return s.count == 1;
    if (a == @selector(trashSelected:))
        return s.count && (!is_in_trash(s[0].url) || put_back_place(s[0].url) != nil);
    if (a == @selector(putBack:))
        return s.count && put_back_place(s[0].url) != nil;
    if (a == @selector(emptyTrash:))
        return trash_items().count > 0;
    if (a == @selector(openApart:) || a == @selector(openInTab:))
        return [[s valueForKey:@"folder"] containsObject:@YES];
    if (a == @selector(openSelected:) || a == @selector(openWith:) || a == @selector(openWithOther:) || a == @selector(toggleTag:) || a == @selector(editTags:) || a == @selector(copy:) || a == @selector(duplicateSelected:) || a == @selector(previewSelected:))
        return s.count > 0;
    return YES;
}

@end
