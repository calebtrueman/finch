/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* A file as it's shown, and what a folder holds. */
#import "Files.h"
#include <fts.h>
#include <sys/stat.h>

NSString *
shown_name(NSURL *url)
{
    NSString *n = url.lastPathComponent;
    if ([url.path isEqualToString:@"/"]) {
        NSString *volume = nil;
        [url getResourceValue:&volume forKey:NSURLVolumeNameKey error:NULL];
        return volume.length ? volume : @"Computer";
    }
    if ([n isEqualToString:@".Trash"] && same_file(url, trash_folder()))
        return @"Trash";
    if (n.length > 4 && [n.pathExtension.lowercaseString isEqualToString:@"app"])
        n = n.stringByDeletingPathExtension;
    return [n stringByReplacingOccurrencesOfString:@":" withString:@"/"];
}

NSString *
disk_name(NSString *shown)
{
    return [shown stringByReplacingOccurrencesOfString:@"/" withString:@":"];
}

NSString *
shown_size(long long bytes)
{
    return bytes < 0 ? @"--" : [NSByteCountFormatter stringFromByteCount:bytes countStyle:NSByteCountFormatterCountStyleFile];
}

NSString *
shown_date(NSDate *date)
{
    static NSDateFormatter *time, *far;
    if (!time) {
        time = [NSDateFormatter new];
        time.dateStyle = NSDateFormatterNoStyle;
        time.timeStyle = NSDateFormatterShortStyle;
        far = [NSDateFormatter new];
        far.dateStyle = NSDateFormatterMediumStyle;
        far.timeStyle = NSDateFormatterNoStyle;
    }
    NSCalendar *c = NSCalendar.currentCalendar;
    if (!date)
        return @"--";
    if ([c isDateInToday:date])
        return [@"Today, " stringByAppendingString:[time stringFromDate:date]];
    if ([c isDateInYesterday:date])
        return [@"Yesterday, " stringByAppendingString:[time stringFromDate:date]];
    return [far stringFromDate:date];
}

NSURL *
trash_folder(void)
{
    return [[NSURL fileURLWithPath:NSHomeDirectory() isDirectory:YES] URLByAppendingPathComponent:@".Trash" isDirectory:YES];
}

BOOL
same_file(NSURL *a, NSURL *b)
{
    struct stat x, y;
    return a && b && lstat(a.fileSystemRepresentation, &x) == 0 && lstat(b.fileSystemRepresentation, &y) == 0 &&
           x.st_ino == y.st_ino && x.st_dev == y.st_dev;
}

BOOL
is_in_trash(NSURL *url)
{
    NSURL *trash = trash_folder();
    for (NSURL *u = url.URLByDeletingLastPathComponent; u.path.length > 1; u = u.URLByDeletingLastPathComponent)
        if (same_file(u, trash))
            return YES;
    return NO;
}

static NSArray<NSURLResourceKey> *
item_keys(void)
{
    return @[ NSURLIsDirectoryKey, NSURLIsPackageKey, NSURLIsApplicationKey, NSURLIsSymbolicLinkKey, NSURLFileSizeKey,
              NSURLContentModificationDateKey, NSURLLocalizedTypeDescriptionKey ];
}

@implementation FileItem {
    NSImage *_icon;
}

+ (instancetype)itemWithURL:(NSURL *)url
{
    FileItem *i = [self new];
    NSDictionary *v = [url resourceValuesForKeys:item_keys() error:NULL];
    i->_url = url;
    i->_name = shown_name(url);
    BOOL directory = [v[NSURLIsDirectoryKey] boolValue], link = [v[NSURLIsSymbolicLinkKey] boolValue];
    i->_app = [v[NSURLIsApplicationKey] boolValue];
    i->_folder = directory && ![v[NSURLIsPackageKey] boolValue] && !i->_app;
    if (link) { /* one to a folder is gone into like the folder */
        struct stat st;
        i->_folder = stat(url.fileSystemRepresentation, &st) == 0 && S_ISDIR(st.st_mode);
    }
    i->_kind = link ? @"Link" : v[NSURLLocalizedTypeDescriptionKey] ?: directory ? @"Folder" : @"Document";
    i->_size = directory || !v[NSURLFileSizeKey] ? -1 : [v[NSURLFileSizeKey] longLongValue];
    i->_modified = v[NSURLContentModificationDateKey];
    return i;
}

- (NSString *)where { return shown_name(_url.URLByDeletingLastPathComponent); }

- (NSImage *)icon
{
    if (!_icon)
        _icon = [NSWorkspace.sharedWorkspace iconForFile:_url.path];
    return _icon;
}

@end

NSArray<FileItem *> *
items_in(NSURL *folder, BOOL hidden, NSError **error)
{
    /* (the names a listing gives keep the way that was gone, where a link leads elsewhere) */
    NSArray *urls = [NSFileManager.defaultManager contentsOfDirectoryAtURL:folder includingPropertiesForKeys:item_keys()
                                                                   options:hidden ? 0 : NSDirectoryEnumerationSkipsHiddenFiles error:error];
    if (!urls)
        return nil;
    NSMutableArray *items = [NSMutableArray arrayWithCapacity:urls.count];
    for (NSURL *u in urls)
        @autoreleasepool {
            [items addObject:[FileItem itemWithURL:[folder URLByAppendingPathComponent:u.lastPathComponent]]];
        }
    return items;
}

void
search_in(NSURL *folder, NSString *text, BOOL hidden, BOOL (^more)(NSArray<FileItem *> *, BOOL))
{
    NSDirectoryEnumerationOptions o = NSDirectoryEnumerationSkipsPackageDescendants | (hidden ? 0 : NSDirectoryEnumerationSkipsHiddenFiles);
    NSDirectoryEnumerator *e = [NSFileManager.defaultManager enumeratorAtURL:folder includingPropertiesForKeys:nil options:o
                                                                errorHandler:^BOOL(NSURL *u, NSError *error) { return YES; }];
    NSMutableArray *found = [NSMutableArray array];
    NSTimeInterval told = NSProcessInfo.processInfo.systemUptime;
    NSUInteger seen = 0;
    for (;;) {
        @autoreleasepool {
            NSURL *u = e.nextObject;
            if (!u)
                break;
            if ([shown_name(u) rangeOfString:text options:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch].length)
                [found addObject:[FileItem itemWithURL:u]];
            if (++seen % 64 == 0 && NSProcessInfo.processInfo.systemUptime - told > 0.15) {
                if (!more([found copy], NO))
                    return;
                [found removeAllObjects];
                told = NSProcessInfo.processInfo.systemUptime;
            }
        }
    }
    more(found, YES);
}

void
count_in(NSURL *folder, BOOL (^counted)(long long, long, BOOL))
{
    char *paths[] = {(char *)folder.fileSystemRepresentation, NULL};
    FTS *f = fts_open(paths, FTS_PHYSICAL | FTS_NOCHDIR, NULL);
    long long bytes = 0;
    long files = 0;
    for (FTSENT *e; f && (e = fts_read(f));) {
        if (e->fts_info != FTS_F && e->fts_info != FTS_SL)
            continue;
        bytes += e->fts_statp->st_size;
        if (++files % 2000 == 0 && !counted(bytes, files, NO)) {
            fts_close(f);
            return;
        }
    }
    if (f)
        fts_close(f);
    counted(bytes, files, YES);
}
