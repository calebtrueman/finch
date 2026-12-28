/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Get Info: a small window with what is known about an item. */
#import "Files.h"
#include <grp.h>
#include <pwd.h>
#include <sys/stat.h>
#include <sys/xattr.h>
#include <unistd.h>

@interface InfoWindow : NSWindowController <NSWindowDelegate, NSTextFieldDelegate>
@property NSURL *item;
@end

static NSMutableArray<InfoWindow *> *infos;

static NSString *
what_may(mode_t bits)
{
    NSMutableArray *a = [NSMutableArray array];
    if (bits & 4)
        [a addObject:@"read"];
    if (bits & 2)
        [a addObject:@"write"];
    if (bits & 1)
        [a addObject:@"run"];
    return a.count ? [a componentsJoinedByString:@", "] : @"nothing";
}

@implementation InfoWindow {
    BOOL _closed;
    NSTextField *_tags;
    NSPopUpButton *_opens;
}

- (instancetype)initWithItem:(NSURL *)url
{
    NSPanel *w = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 320, 380)
                                            styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable backing:NSBackingStoreBuffered defer:NO];
    if (!(self = [super initWithWindow:w]))
        return nil;
    _item = url;
    w.releasedWhenClosed = NO;
    w.hidesOnDeactivate = NO;
    w.delegate = self;
    w.title = [NSString stringWithFormat:@"%@ Info", shown_name(url)];
    [self fill];
    return self;
}

- (void)windowWillClose:(NSNotification *)n
{
    _closed = YES;
    [infos removeObject:self];
}

#pragma mark What opens it

static BOOL
same_app(NSURL *a, NSURL *b)
{
    return a && b && [a.path.stringByResolvingSymlinksInPath isEqualToString:b.path.stringByResolvingSymlinksInPath];
}

- (NSString *)likeIt
{
    NSString *ext = _item.pathExtension;
    return ext.length ? [NSString stringWithFormat:@"All “.%@” Files", ext] : @"All Files Like It";
}

- (NSPopUpButton *)appChoice
{
    NSWorkspace *ws = NSWorkspace.sharedWorkspace;
    _opens = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    _opens.target = self;
    _opens.action = @selector(appChosen:);
    [_opens setAccessibilityLabel:@"Opens with"];
    [self listApps:[ws URLForApplicationToOpenURL:_item]];
    return _opens;
}

- (void)listApps:(NSURL *)now
{
    NSMutableArray<NSURL *> *apps = [[NSWorkspace.sharedWorkspace URLsForApplicationsToOpenURL:_item] mutableCopy];
    NSUInteger at = [apps indexOfObjectPassingTest:^BOOL(NSURL *u, NSUInteger i, BOOL *stop) { return same_app(u, now); }];
    if (now && at == NSNotFound)
        [apps insertObject:now atIndex:at = 0];
    [_opens removeAllItems];
    if (!now)
        [_opens addItemWithTitle:@"No app"];
    for (NSURL *u in apps) {
        [_opens addItemWithTitle:@""];
        NSMenuItem *i = _opens.lastItem;
        i.title = shown_name(u);
        i.representedObject = u;
        NSImage *icon = [[NSWorkspace.sharedWorkspace iconForFile:u.path] copy];
        icon.size = NSMakeSize(16, 16);
        i.image = icon;
    }
    [_opens.menu addItem:NSMenuItem.separatorItem];
    [_opens addItemWithTitle:@"Other App…"];
    [_opens selectItemAtIndex:now ? (NSInteger)at : 0];
}

- (NSButton *)forAllButton
{
    NSButton *b = [NSButton buttonWithTitle:[@"Use for " stringByAppendingString:[self likeIt]] target:self action:@selector(useForAll:)];
    b.enabled = _opens.selectedItem.representedObject != nil;
    b.identifier = @"all";
    return b;
}

- (void)failed:(NSError *)e
{
    if (!e)
        return;
    dispatch_async(dispatch_get_main_queue(), ^{
        NSAlert *a = [NSAlert new];
        a.messageText = @"The app can’t be chosen.";
        a.informativeText = e.localizedDescription ?: @"";
        [a beginSheetModalForWindow:self.window completionHandler:nil];
    });
}

- (void)choose:(NSURL *)app
{
    [NSWorkspace.sharedWorkspace setDefaultApplicationAtURL:app toOpenFileAtURL:_item completionHandler:^(NSError *e) { [self failed:e]; }];
    [self listApps:app];
    for (NSView *v in self.window.contentView.subviews)
        if ([v.identifier isEqualToString:@"all"])
            ((NSButton *)v).enabled = YES;
}

/* For this item alone. */
- (void)appChosen:(id)sender
{
    NSURL *app = _opens.selectedItem.representedObject;
    if (app) {
        [self choose:app];
        return;
    }
    NSURL *was = [NSWorkspace.sharedWorkspace URLForApplicationToOpenURL:_item];
    if (_opens.indexOfSelectedItem != _opens.numberOfItems - 1)
        return;
    NSOpenPanel *p = [NSOpenPanel openPanel];
    p.directoryURL = [NSURL fileURLWithPath:@"/Applications" isDirectory:YES];
    p.allowedContentTypes = @[ UTTypeApplicationBundle ];
    p.prompt = @"Choose";
    [p beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r) {
        if (r == NSModalResponseOK && p.URL)
            [self choose:p.URL];
        else
            [self listApps:was];
    }];
}

/* For its type; what was chosen for this one alone isn't needed any more. */
- (void)useForAll:(NSButton *)sender
{
    NSURL *app = _opens.selectedItem.representedObject, *item = _item;
    if (!app)
        return;
    [NSWorkspace.sharedWorkspace setDefaultApplicationAtURL:app toOpenContentTypeOfFileAtURL:item completionHandler:^(NSError *e) {
        if (!e)
            removexattr(item.fileSystemRepresentation, "com.apple.LaunchServices.OpenWith", 0);
        [self failed:e];
    }];
    sender.enabled = NO;
}

#pragma mark Tags

- (void)controlTextDidEndEditing:(NSNotification *)n
{
    NSArray *tags = tags_in(_tags.stringValue);
    if (n.object != _tags || [tags isEqualToArray:tags_of(_item)])
        return;
    Work *w = [Work moves:@[ [Change tagsOf:_item from:tags_of(_item) to:tags] ]];
    __weak Work *work = w;
    w.finished = ^{
        [History.shared did:@"Tags" changes:work.done];
        if (work.errors.count) {
            NSBeep();
            self->_tags.stringValue = [tags_of(self->_item) componentsJoinedByString:@", "];
        }
        [NSNotificationCenter.defaultCenter postNotificationName:TagsChanged object:nil];
    };
    [w start];
}

- (void)fill
{
    FileItem *item = [FileItem itemWithURL:_item];
    NSMutableArray<NSArray *> *rows = [NSMutableArray array];
    void (^add)(NSString *, NSString *) = ^(NSString *what, NSString *value) {
        if (value.length)
            [rows addObject:@[ what, value ]];
    };
    struct stat st = {0};
    BOOL known = lstat(_item.fileSystemRepresentation, &st) == 0;
    BOOL directory = known && S_ISDIR(st.st_mode);
    add(@"Kind", item.kind);
    NSUInteger sizeRow = rows.count;
    add(@"Size", directory ? @"Counting…" : st.st_size < 1000 ? shown_size(st.st_size) : [NSString stringWithFormat:@"%@ (%@ bytes)", shown_size(st.st_size),
                                                       [NSNumberFormatter localizedStringFromNumber:@(st.st_size) numberStyle:NSNumberFormatterDecimalStyle]]);
    add(@"Where", _item.path.stringByDeletingLastPathComponent);
    if (known && S_ISLNK(st.st_mode))
        add(@"Leads to", [NSFileManager.defaultManager destinationOfSymbolicLinkAtPath:_item.path error:NULL]);
    NSDate *made = nil;
    [_item getResourceValue:&made forKey:NSURLCreationDateKey error:NULL];
    add(@"Made", made ? shown_date(made) : nil);
    add(@"Changed", shown_date(item.modified));
    if (item.app) {
        NSString *version = [NSBundle bundleWithURL:_item].infoDictionary[@"CFBundleShortVersionString"];
        add(@"Version", [version isKindOfClass:NSString.class] ? version : nil);
    } else if (!item.folder) {
        [rows addObject:@[ @"Opens with", @"", [self appChoice] ]];
        [rows addObject:@[ @"", @"", [self forAllButton] ]];
    }
    _tags = [NSTextField textFieldWithString:[item.tags componentsJoinedByString:@", "]];
    _tags.placeholderString = @"Separate with commas";
    _tags.usesSingleLineMode = YES;
    _tags.delegate = self;
    [_tags setAccessibilityLabel:@"Tags"];
    [rows addObject:@[ @"Tags", @"", _tags ]];
    if (known) {
        struct passwd *pw = getpwuid(st.st_uid);
        NSString *owner = pw ? @(pw->pw_name) : [NSString stringWithFormat:@"%u", st.st_uid];
        struct group *gr = getgrgid(st.st_gid);
        NSString *group = gr ? @(gr->gr_name) : [NSString stringWithFormat:@"%u", st.st_gid];
        add([NSString stringWithFormat:@"%@ may", owner], what_may(st.st_mode >> 6 & 7));
        add([NSString stringWithFormat:@"%@ may", group], what_may(st.st_mode >> 3 & 7));
        add(@"Others may", what_may(st.st_mode & 7));
    }
    CGFloat h = 92 + 14;
    for (NSArray *r in rows)
        h += r.count > 2 ? 30 : 22;
    NSView *v = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 320, h)];
    NSImageView *icon = [[NSImageView alloc] initWithFrame:NSMakeRect(20, h - 78, 60, 60)];
    icon.image = item.icon;
    icon.imageScaling = NSImageScaleProportionallyUpOrDown;
    [v addSubview:icon];
    NSTextField *name = [NSTextField wrappingLabelWithString:item.name];
    name.font = [NSFont systemFontOfSize:14 weight:NSFontWeightSemibold];
    name.frame = NSMakeRect(92, h - 68, 212, 38);
    name.maximumNumberOfLines = 2;
    name.cell.truncatesLastVisibleLine = YES;
    [v addSubview:name];
    __block NSTextField *size = nil;
    __block CGFloat y = h - 92;
    [rows enumerateObjectsUsingBlock:^(NSArray *r, NSUInteger i, BOOL *stop) {
        y -= r.count > 2 ? 30 : 22;
        NSTextField *what = plain_label(r[0]), *value = plain_label(r[1]);
        what.alignment = NSTextAlignmentRight;
        what.textColor = NSColor.secondaryLabelColor;
        what.frame = NSMakeRect(12, y + (r.count > 2 ? 5 : 0), 96, 17);
        [v addSubview:what];
        if (r.count > 2) {
            NSView *control = r[2];
            control.frame = NSMakeRect(114, y + 1, 192, 25);
            [v addSubview:control];
            return;
        }
        value.frame = NSMakeRect(116, y, 192, 17);
        value.selectable = YES;
        value.toolTip = r[1];
        [v addSubview:value];
        if (i == sizeRow)
            size = value;
    }];
    [self.window setContentSize:v.frame.size];
    self.window.contentView = v;
    [self.window makeFirstResponder:nil];
    if (!directory)
        return;
    NSURL *url = _item;
    NSTextField *shows = size;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        count_in(url, ^BOOL(long long bytes, long files, BOOL done) {
            dispatch_async(dispatch_get_main_queue(), ^{
                shows.stringValue = [NSString stringWithFormat:@"%@%@ in %@ file%s", shown_size(bytes), done ? @"" : @"…",
                                                               [NSNumberFormatter localizedStringFromNumber:@(files) numberStyle:NSNumberFormatterDecimalStyle],
                                                               files == 1 ? "" : "s"];
            });
            return !self->_closed;
        });
    });
}

@end

void
show_info(NSURL *item)
{
    for (InfoWindow *i in infos)
        if (same_file(i.item, item)) {
            [i.window makeKeyAndOrderFront:nil];
            return;
        }
    InfoWindow *i = [[InfoWindow alloc] initWithItem:item];
    if (!infos)
        infos = [NSMutableArray array];
    if (infos.count)
        [i.window setFrameTopLeftPoint:NSMakePoint(NSMinX(infos.lastObject.window.frame) + 24, NSMaxY(infos.lastObject.window.frame) - 24)];
    else
        [i.window center];
    [infos addObject:i];
    [i showWindow:nil];
}
