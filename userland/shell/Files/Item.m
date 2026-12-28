/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* A file as it's shown, and what a folder holds. */
#import "Files.h"
#include <fts.h>
#include <sys/mount.h>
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
    if ([n hasPrefix:@"."] || [url.URLByDeletingLastPathComponent.lastPathComponent isEqualToString:@".Trashes"])
        for (NSURL *t in trash_folders())
            if (same_file(url, t))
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

#pragma mark Tags

NSArray<NSString *> *
tags_of(NSURL *url)
{
    NSArray *tags = nil;
    [[NSURL fileURLWithPath:url.path] getResourceValue:&tags forKey:NSURLTagNamesKey error:NULL]; /* (not what the URL remembers) */
    return tags ?: @[];
}

NSNotificationName const TagsChanged = @"TagsChanged";

BOOL
has_tag(NSArray<NSString *> *tags, NSString *tag)
{
    for (NSString *t in tags)
        if ([t localizedCaseInsensitiveCompare:tag] == NSOrderedSame)
            return YES;
    return NO;
}

static NSArray<NSString *> *
coloured(void)
{
    return @[ @"Red", @"Orange", @"Yellow", @"Green", @"Blue", @"Purple", @"Gray" ];
}

NSArray<NSString *> *
known_tags(void)
{
    NSMutableArray *all = [coloured() mutableCopy];
    for (NSString *t in [NSUserDefaults.standardUserDefaults stringArrayForKey:@"Tags"])
        if (!has_tag(all, t))
            [all addObject:t];
    return all;
}

NSArray<NSString *> *
given_tags(void)
{
    return [NSUserDefaults.standardUserDefaults stringArrayForKey:@"GivenTags"] ?: @[];
}

void
forget_tag(NSString *tag)
{
    [NSUserDefaults.standardUserDefaults setObject:[given_tags() filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSString *t, NSDictionary *b) {
        return [t localizedCaseInsensitiveCompare:tag] != NSOrderedSame;
    }]] forKey:@"GivenTags"];
}

BOOL
set_tags(NSURL *url, NSArray<NSString *> *tags, NSError **error)
{
    if (![url setResourceValue:tags forKey:NSURLTagNamesKey error:error])
        return NO;
    NSMutableArray *given = [given_tags() mutableCopy];
    NSUInteger before = given.count;
    for (NSString *t in tags)
        if (!has_tag(given, t))
            [given addObject:t];
    if (given.count > before)
        [NSUserDefaults.standardUserDefaults setObject:given forKey:@"GivenTags"];
    NSArray *known = known_tags();
    NSMutableArray *others = [[known subarrayWithRange:NSMakeRange(7, known.count - 7)] mutableCopy];
    NSUInteger had = others.count;
    for (NSString *t in tags)
        if (!has_tag(known, t) && !has_tag(others, t))
            [others addObject:t];
    if (others.count > had)
        [NSUserDefaults.standardUserDefaults setObject:others.count > 40 ? [others subarrayWithRange:NSMakeRange(others.count - 40, 40)] : others forKey:@"Tags"];
    return YES;
}

/* A dot in the tag's colour, with an edge of the paper's that sets it off on a selected row; a ring for one that has none. */
NSImage *
tag_dots(NSArray<NSString *> *tags)
{
    NSUInteger n = MIN(tags.count, 3);
    if (!n)
        return nil;
    NSImage *i = [NSImage imageWithSize:NSMakeSize(10 + 7 * (n - 1), 10) flipped:NO drawingHandler:^BOOL(NSRect r) {
        NSArray *colours = @[ NSColor.systemRedColor, NSColor.systemOrangeColor, NSColor.systemYellowColor, NSColor.systemGreenColor,
                              NSColor.systemBlueColor, NSColor.systemPurpleColor, NSColor.systemGrayColor ];
        for (NSUInteger k = n; k-- > 0;) {
            NSUInteger c = [coloured() indexOfObjectPassingTest:^BOOL(NSString *s, NSUInteger x, BOOL *stop) { return [s caseInsensitiveCompare:tags[k]] == NSOrderedSame; }];
            NSBezierPath *dot = [NSBezierPath bezierPathWithOvalInRect:c == NSNotFound ? NSMakeRect(1 + 7 * k, 1, 8, 8) : NSMakeRect(0.75 + 7 * k, 0.75, 8.5, 8.5)];
            [c == NSNotFound ? NSColor.controlBackgroundColor : colours[c] setFill];
            [dot fill];
            [c == NSNotFound ? NSColor.secondaryLabelColor : NSColor.controlBackgroundColor setStroke];
            dot.lineWidth = c == NSNotFound ? 1 : 1.5;
            [dot stroke];
        }
        return YES;
    }];
    i.accessibilityDescription = [@"Tags: " stringByAppendingString:[tags componentsJoinedByString:@", "]];
    return i;
}

#pragma mark Places

NSURL *
trash_folder(void)
{
    NSURL *t = [[NSURL fileURLWithPath:NSHomeDirectory() isDirectory:YES] URLByAppendingPathComponent:@".Trash" isDirectory:YES];
    /* (a new account has none; one can look into it all the same) */
    static dispatch_once_t once;
    dispatch_once(&once, ^{ mkdir(t.fileSystemRepresentation, 0700); });
    return t;
}

/* The volumes one sees, but for the one all else is on. */
NSArray<NSURL *> *
volumes(void)
{
    NSMutableArray *found = [NSMutableArray array];
    const char *more = getenv("FINCH_FILES_VOLUMES"); /* (a test's, which are mounted where only it looks) */
    struct statfs *m = NULL;
    int n = getfsstat(NULL, 0, MNT_NOWAIT);
    if (n <= 0 || !(m = calloc((size_t)n + 4, sizeof *m)))
        return found;
    n = getfsstat(m, (n + 4) * (int)sizeof *m, MNT_NOWAIT);
    for (int i = 0; i < n; i++)
        if ((!strncmp(m[i].f_mntonname, "/Volumes/", 9) && !(m[i].f_flags & MNT_DONTBROWSE)) ||
            (more && *more && !strncmp(m[i].f_mntonname, more, strlen(more)) && m[i].f_mntonname[strlen(more)] == '/'))
            [found addObject:[NSURL fileURLWithFileSystemRepresentation:m[i].f_mntonname isDirectory:YES relativeToURL:nil]];
    free(m);
    return found;
}

NSURL *
volume_of(NSURL *url)
{
    struct statfs fs;
    NSURL *in = url;
    struct stat st;
    if (lstat(url.fileSystemRepresentation, &st) == 0 && S_ISLNK(st.st_mode))
        in = url.URLByDeletingLastPathComponent;
    return statfs(in.fileSystemRepresentation, &fs) == 0 ? [NSURL fileURLWithFileSystemRepresentation:fs.f_mntonname isDirectory:YES relativeToURL:nil] : nil;
}

BOOL
is_volume(NSURL *url)
{
    for (NSURL *v in volumes())
        if (same_file(v, url))
            return YES;
    return NO;
}

/* The user's own, and theirs on each volume that has one. They are shown as one. */
NSArray<NSURL *> *
trash_folders(void)
{
    NSMutableArray *all = [NSMutableArray arrayWithObject:trash_folder()];
    for (NSURL *v in volumes()) {
        NSURL *t = [v URLByAppendingPathComponent:[NSString stringWithFormat:@".Trashes/%u", getuid()] isDirectory:YES];
        struct stat st;
        if (lstat(t.fileSystemRepresentation, &st) == 0 && S_ISDIR(st.st_mode))
            [all addObject:t];
    }
    return all;
}

NSArray<NSURL *> *
trash_items(void)
{
    NSMutableArray *all = [NSMutableArray array];
    for (NSURL *t in trash_folders())
        for (NSString *n in [NSFileManager.defaultManager contentsOfDirectoryAtPath:t.path error:NULL])
            if (![n isEqualToString:@".DS_Store"])
                [all addObject:[t URLByAppendingPathComponent:n]];
    return all;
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
    if (![url.path containsString:@"/.Trash"])
        return NO;
    NSArray *trashes = trash_folders();
    for (NSURL *u = url.URLByDeletingLastPathComponent; u.path.length > 1; u = u.URLByDeletingLastPathComponent)
        for (NSURL *t in trashes)
            if (same_file(u, t))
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
    i->_tags = tags_of(url);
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
    if (same_file(folder, trash_folder()))
        for (NSURL *u in trash_items())
            if (!same_file(u.URLByDeletingLastPathComponent, folder) && (hidden || ![u.lastPathComponent hasPrefix:@"."]))
                [items addObject:[FileItem itemWithURL:u]];
    return items;
}

void
search_in(NSURL *folder, NSString *text, BOOL hidden, BOOL (^more)(NSArray<FileItem *> *, BOOL))
{
    NSDirectoryEnumerationOptions o = NSDirectoryEnumerationSkipsPackageDescendants | (hidden ? 0 : NSDirectoryEnumerationSkipsHiddenFiles);
    NSDirectoryEnumerator *e = [NSFileManager.defaultManager enumeratorAtURL:folder includingPropertiesForKeys:nil options:o
                                                                errorHandler:^BOOL(NSURL *u, NSError *error) { return YES; }];
    NSString *tag = [text.lowercaseString hasPrefix:@"tag:"] ? [[text substringFromIndex:4] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] : nil;
    NSMutableArray *found = [NSMutableArray array];
    NSTimeInterval told = NSProcessInfo.processInfo.systemUptime;
    NSUInteger seen = 0;
    for (;;) {
        @autoreleasepool {
            NSURL *u = e.nextObject;
            if (!u)
                break;
            if (tag ? has_tag(tags_of(u), tag) : [shown_name(u) rangeOfString:text options:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch].length || has_tag(tags_of(u), text))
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
