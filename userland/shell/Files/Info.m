/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Get Info: a small window with what is known about an item. */
#import "Files.h"
#include <grp.h>
#include <pwd.h>
#include <sys/stat.h>
#include <unistd.h>

@interface InfoWindow : NSWindowController <NSWindowDelegate>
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

- (void)fill
{
    FileItem *item = [FileItem itemWithURL:_item];
    NSMutableArray<NSArray<NSString *> *> *rows = [NSMutableArray array];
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
        NSURL *app = [NSWorkspace.sharedWorkspace URLForApplicationToOpenURL:_item];
        add(@"Opens with", app ? shown_name(app) : @"No app");
    }
    if (known) {
        struct passwd *pw = getpwuid(st.st_uid);
        NSString *owner = pw ? @(pw->pw_name) : [NSString stringWithFormat:@"%u", st.st_uid];
        struct group *gr = getgrgid(st.st_gid);
        NSString *group = gr ? @(gr->gr_name) : [NSString stringWithFormat:@"%u", st.st_gid];
        add([NSString stringWithFormat:@"%@ may", owner], what_may(st.st_mode >> 6 & 7));
        add([NSString stringWithFormat:@"%@ may", group], what_may(st.st_mode >> 3 & 7));
        add(@"Others may", what_may(st.st_mode & 7));
    }
    CGFloat h = 92 + rows.count * 22 + 14;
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
    [rows enumerateObjectsUsingBlock:^(NSArray<NSString *> *r, NSUInteger i, BOOL *stop) {
        CGFloat y = h - 92 - 22 * (CGFloat)(i + 1);
        NSTextField *what = plain_label(r[0]), *value = plain_label(r[1]);
        what.alignment = NSTextAlignmentRight;
        what.textColor = NSColor.secondaryLabelColor;
        what.frame = NSMakeRect(12, y, 96, 17);
        value.frame = NSMakeRect(116, y, 192, 17);
        value.selectable = YES;
        value.toolTip = r[1];
        [v addSubview:what];
        [v addSubview:value];
        if (i == sizeRow)
            size = value;
    }];
    [self.window setContentSize:v.frame.size];
    self.window.contentView = v;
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
