/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * NSURL's resource values: a file's properties by key (name, kind, size,
 * dates, permissions, type identifier, ...), from lstat(2) and friends.
 * What each key returns for files, directories, packages, symbolic links
 * and missing files is as measured on macOS 26.4. Type identifiers and
 * their descriptions come from Finch's UniformTypeIdentifiers, loaded when
 * first asked for (Apple's Foundation asks LaunchServices).
 */
#import <Foundation/Foundation.h>
#include "Foundation_Finch.h"
#include <dlfcn.h>
#include <sys/attr.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <sys/xattr.h>
#include <unistd.h>

/* UniformTypeIdentifiers' private lookups (UTFinch.m there). */
typedef NSString *(*TypeForPath)(NSString *path, BOOL directory, BOOL package);
typedef NSString *(*TypeDescription)(NSString *identifier);

static TypeForPath type_for_path;
static TypeDescription type_description;

static void
load_types(void)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *h = dlopen("/System/Library/Frameworks/UniformTypeIdentifiers.framework/UniformTypeIdentifiers",
                         RTLD_LAZY | RTLD_GLOBAL);
        if (h) {
            type_for_path = (TypeForPath)dlsym(h, "_UTFinchTypeIdentifierForPath");
            type_description = (TypeDescription)dlsym(h, "_UTFinchLocalizedDescription");
        }
    });
}

/* Directories with these extensions are packages (bundles) whatever they hold. */
static BOOL
package_extension(NSString *ext)
{
    static NSSet *set;
    if (!set)
        set = [[NSSet alloc] initWithObjects:@"app", @"bundle", @"plugin", @"kext", @"rtfd", @"pkg",
                                             @"mpkg", @"xpc", @"appex", @"qlgenerator", @"mdimporter", @"prefPane",
                                             @"saver", @"dSYM", @"xcodeproj", @"xcworkspace", @"playground",
                                             @"photoslibrary", @"pages", @"numbers", @"key", @"docset", @"nib", @"wdgt",
                                             @"service", @"menu", @"workflow", @"action", @"definition", @"scptd", @"osax",
                                             @"sparsebundle", @"download", @"dext", @"systemextension", @"storyboardc",
                                             @"xcdatamodeld", @"xctest", @"ideplugin", nil];
    return [set containsObject:ext];
}

static NSError *
no_such_file(NSURL *url)
{
    return [NSError errorWithDomain:NSCocoaErrorDomain
                               code:NSFileReadNoSuchFileError
                           userInfo:@{NSURLErrorKey : url, NSFilePathErrorKey : [url path] ?: @""}];
}

static NSDate *
date_of(struct timespec ts)
{
    return [NSDate dateWithTimeIntervalSince1970:(double)ts.tv_sec + ts.tv_nsec / 1e9];
}

#pragma mark - Tags and labels

/* A label, one of seven colours, is in the Finder's flags of an item (in com.apple.FinderInfo); its
   tags are a property list, each a name and, on a line of its own, its colour's number. */
#define TAGS "com.apple.metadata:_kMDItemUserTags"
#define FINDER_INFO "com.apple.FinderInfo"

static NSArray<NSString *> *
label_names(void)
{
    return @[ @"None", @"Gray", @"Green", @"Purple", @"Blue", @"Yellow", @"Red", @"Orange" ];
}

static int
label_of(const char *path)
{
    uint8_t info[32] = {0};
    return getxattr(path, FINDER_INFO, info, sizeof info, 0, XATTR_NOFOLLOW) >= 10 ? info[9] >> 1 & 7 : 0;
}

static BOOL
set_label(const char *path, int label)
{
    static const uint8_t none[32];
    uint8_t info[32] = {0};
    BOOL had = getxattr(path, FINDER_INFO, info, sizeof info, 0, XATTR_NOFOLLOW) > 0;
    info[9] = (uint8_t)((info[9] & ~0xe) | label << 1);
    if (memcmp(info, none, sizeof info) == 0)
        return !had || removexattr(path, FINDER_INFO, XATTR_NOFOLLOW) == 0;
    return setxattr(path, FINDER_INFO, info, sizeof info, 0, XATTR_NOFOLLOW) == 0;
}

/* nil without any. An item with a label only has the tag of its colour. */
static NSArray<NSString *> *
tags_of(const char *path)
{
    NSMutableArray *tags = [NSMutableArray array];
    ssize_t n = getxattr(path, TAGS, NULL, 0, 0, XATTR_NOFOLLOW);
    NSMutableData *d = n > 0 ? [NSMutableData dataWithLength:(NSUInteger)n] : nil;
    if (d && getxattr(path, TAGS, [d mutableBytes], [d length], 0, XATTR_NOFOLLOW) == n) {
        id list = [NSPropertyListSerialization propertyListWithData:d options:0 format:NULL error:NULL];
        for (NSString *t in [list isKindOfClass:[NSArray class]] ? list : @[]) {
            NSString *name = [t isKindOfClass:[NSString class]] ? [[t componentsSeparatedByString:@"\n"] objectAtIndex:0] : nil;
            if ([name length])
                [tags addObject:name];
        }
    }
    int label = label_of(path);
    if (![tags count] && label)
        [tags addObject:[label_names() objectAtIndex:(NSUInteger)label]];
    return [tags count] ? tags : nil;
}

/* The label becomes the colour of the last tag that has one, as on macOS. */
static BOOL
set_tags(const char *path, NSArray *tags)
{
    NSMutableArray *list = [NSMutableArray array];
    int label = 0;
    for (NSString *t in tags) {
        if (![t isKindOfClass:[NSString class]])
            return NO;
        NSArray<NSString *> *parts = [t componentsSeparatedByString:@"\n"];
        int color = 0;
        for (int i = 1; i < 8 && [parts count] == 1; i++)
            if ([t caseInsensitiveCompare:[label_names() objectAtIndex:(NSUInteger)i]] == NSOrderedSame)
                color = i;
        [list addObject:[NSString stringWithFormat:@"%@\n%d", t, color]];
        if ([parts count] > 1)
            color = [[parts objectAtIndex:1] intValue] & 7;
        if (color)
            label = color;
    }
    NSData *d = [NSPropertyListSerialization dataWithPropertyList:list format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL];
    return setxattr(path, TAGS, [d bytes], [d length], 0, XATTR_NOFOLLOW) == 0 && set_label(path, label);
}

static NSError *
posix_failure(NSURL *url)
{
    int e = errno;
    return [NSError errorWithDomain:NSCocoaErrorDomain
                               code:e == EROFS ? NSFileWriteVolumeReadOnlyError : e == EACCES || e == EPERM ? NSFileWriteNoPermissionError : NSFileWriteUnknownError
                           userInfo:@{NSURLErrorKey : url, NSUnderlyingErrorKey : [NSError errorWithDomain:NSPOSIXErrorDomain code:e userInfo:nil]}];
}

@implementation NSURL (NSURLResources)

/* Keys that answer without the file existing: these, and keys this doesn't know. */
static BOOL
answers_without_file(NSString *key)
{
    static NSSet *needsFile;
    if (!needsFile)
        needsFile = [[NSSet alloc] initWithObjects:NSURLNameKey, NSURLLocalizedNameKey, NSURLIsRegularFileKey,
                        NSURLIsDirectoryKey, NSURLIsSymbolicLinkKey, NSURLIsAliasFileKey, NSURLIsVolumeKey,
                        NSURLIsPackageKey, NSURLIsApplicationKey, NSURLHasHiddenExtensionKey, NSURLIsHiddenKey,
                        NSURLIsReadableKey, NSURLIsWritableKey, NSURLIsExecutableKey, NSURLIsUserImmutableKey,
                        NSURLIsSystemImmutableKey, NSURLIsMountTriggerKey, NSURLLabelNumberKey, NSURLLocalizedLabelKey,
                        NSURLLabelColorKey, NSURLTagNamesKey, NSURLLinkCountKey,
                        NSURLFileSizeKey, NSURLTotalFileSizeKey, NSURLFileAllocatedSizeKey,
                        NSURLTotalFileAllocatedSizeKey, NSURLFileResourceTypeKey, NSURLParentDirectoryURLKey,
                        NSURLCanonicalPathKey, NSURLCreationDateKey, NSURLContentModificationDateKey,
                        NSURLAttributeModificationDateKey, NSURLContentAccessDateKey, NSURLFileResourceIdentifierKey,
                        NSURLFileIdentifierKey, NSURLGenerationIdentifierKey, NSURLPreferredIOBlockSizeKey,
                        NSURLVolumeURLKey, NSURLTypeIdentifierKey, NSURLLocalizedTypeDescriptionKey,
                        NSURLContentTypeKey, NSURLFileSecurityKey, nil];
    return ![needsFile containsObject:key];
}

/* (a boolean as one: a comparison's int would box as a number) */
#define BOOLEAN(x) ((x) ? @YES : @NO)

/* The volume a file is on: from statfs(2) and the volume's attributes. */
static id
volume_value(NSString *path, NSString *key)
{
    struct statfs fs;
    if (statfs([path fileSystemRepresentation], &fs) != 0)
        return nil;
    NSString *mount = @(fs.f_mntonname);
    /* (the data volume is seen through the root, as its firmlinks show it) */
    if ([mount isEqualToString:@"/System/Volumes/Data"])
        mount = @"/";
    uint64_t total = (uint64_t)fs.f_blocks * fs.f_bsize, available = (uint64_t)fs.f_bavail * fs.f_bsize;
    if ([key isEqualToString:NSURLVolumeURLKey])
        return [NSURL fileURLWithPath:mount isDirectory:YES];
    if ([key isEqualToString:NSURLVolumeTotalCapacityKey])
        return @(total);
    if ([key isEqualToString:NSURLVolumeAvailableCapacityKey])
        return @(available);
    if ([key isEqualToString:NSURLVolumeAvailableCapacityForImportantUsageKey] ||
        [key isEqualToString:NSURLVolumeAvailableCapacityForOpportunisticUsageKey])
        return @((int64_t)available);
    if ([key isEqualToString:NSURLVolumeResourceCountKey])
        return @(fs.f_files - fs.f_ffree);
    if ([key isEqualToString:NSURLVolumeIsLocalKey])
        return BOOLEAN(fs.f_flags & MNT_LOCAL);
    if ([key isEqualToString:NSURLVolumeIsReadOnlyKey])
        return BOOLEAN(fs.f_flags & MNT_RDONLY);
    if ([key isEqualToString:NSURLVolumeIsRootFileSystemKey])
        return BOOLEAN(fs.f_flags & MNT_ROOTFS);
    if ([key isEqualToString:NSURLVolumeIsBrowsableKey])
        return BOOLEAN(!(fs.f_flags & MNT_DONTBROWSE));
    if ([key isEqualToString:NSURLVolumeIsAutomountedKey])
        return BOOLEAN(fs.f_flags & MNT_AUTOMOUNTED);
    if ([key isEqualToString:NSURLVolumeIsJournalingKey])
        return BOOLEAN(fs.f_flags & MNT_JOURNALED);
    if ([key isEqualToString:NSURLVolumeIsInternalKey])
        return _FinchVolumeSays(@(fs.f_mntonname), @"DADeviceInternal"); /* (nil: it isn't known) */
    if ([key isEqualToString:NSURLVolumeIsRemovableKey])
        return _FinchVolumeSays(@(fs.f_mntonname), @"DAMediaRemovable") ?: @NO;
    if ([key isEqualToString:NSURLVolumeIsEjectableKey])
        return _FinchVolumeSays(@(fs.f_mntonname), @"DAMediaEjectable") ?: @NO;
    if ([key isEqualToString:NSURLVolumeIsEncryptedKey])
        return BOOLEAN(fs.f_flags & MNT_CPROTECT);
    if ([key isEqualToString:NSURLVolumeLocalizedFormatDescriptionKey]) {
        NSString *type = @(fs.f_fstypename);
        return [type isEqualToString:@"apfs"] ? @"APFS" : [type isEqualToString:@"hfs"] ? @"Mac OS Extended" : type.uppercaseString;
    }
    if ([key isEqualToString:NSURLVolumeTypeNameKey])
        return @(fs.f_fstypename);
    if ([key isEqualToString:NSURLVolumeIdentifierKey])
        return [NSData dataWithBytes:&fs.f_fsid length:sizeof fs.f_fsid];
    if ([key isEqualToString:NSURLVolumeMaximumFileSizeKey])
        return @(INT64_MAX);
    if ([key isEqualToString:NSURLVolumeNameKey] || [key isEqualToString:NSURLVolumeLocalizedNameKey]) {
        /* the volume's own name (its label), from its attributes */
        struct {
            uint32_t length;
            attrreference_t name;
            char buf[MAXPATHLEN];
        } __attribute__((packed)) reply;
        struct attrlist attrs = {ATTR_BIT_MAP_COUNT, 0, 0, ATTR_VOL_INFO | ATTR_VOL_NAME, 0, 0, 0};
        if (getattrlist(fs.f_mntonname, &attrs, &reply, sizeof reply, 0) == 0)
            return @((const char *)&reply.name + reply.name.attr_dataoffset);
        return [mount isEqualToString:@"/"] ? @"Macintosh HD" : [mount lastPathComponent];
    }
    if ([key isEqualToString:NSURLVolumeCreationDateKey]) {
        struct {
            uint32_t length;
            struct timespec created;
        } __attribute__((packed)) reply;
        struct attrlist attrs = {ATTR_BIT_MAP_COUNT, 0, 0, ATTR_VOL_INFO, 0, 0, 0};
        attrs.commonattr = ATTR_CMN_CRTIME;
        if (getattrlist(fs.f_mntonname, &attrs, &reply, sizeof reply, 0) == 0)
            return date_of(reply.created);
        return nil;
    }
    if ([key hasPrefix:@"NSURLVolumeSupports"]) {
        /* (APFS's: what Finch's volumes are) */
        static NSSet *supported;
        static dispatch_once_t once;
        dispatch_once(&once, ^{
          supported = [NSSet setWithObjects:NSURLVolumeSupportsPersistentIDsKey, NSURLVolumeSupportsSymbolicLinksKey,
                                            NSURLVolumeSupportsHardLinksKey, NSURLVolumeSupportsJournalingKey,
                                            NSURLVolumeSupportsSparseFilesKey, NSURLVolumeSupportsZeroRunsKey,
                                            NSURLVolumeSupportsCasePreservedNamesKey, NSURLVolumeSupportsRootDirectoryDatesKey,
                                            NSURLVolumeSupportsVolumeSizesKey, NSURLVolumeSupportsRenamingKey,
                                            NSURLVolumeSupportsAdvisoryFileLockingKey, NSURLVolumeSupportsExtendedSecurityKey,
                                            NSURLVolumeSupportsAccessPermissionsKey, NSURLVolumeSupportsFileCloningKey,
                                            NSURLVolumeSupportsSwapRenamingKey, NSURLVolumeSupportsExclusiveRenamingKey,
                                            NSURLVolumeSupportsImmutableFilesKey, NSURLVolumeSupportsCompressionKey, nil];
        });
        return BOOLEAN([supported containsObject:key]);
    }
    return nil;
}

static id
value_for_key(NSURL *url, NSString *key, const struct stat *st, BOOL exists)
{
    NSString *path = [url path];
    NSString *name = [path lastPathComponent];
    if ([key isEqualToString:NSURLPathKey])
        return path;
    if ([key isEqualToString:NSURLIsExcludedFromBackupKey])
        return @NO;
    if ([key isEqualToString:NSURLIsUbiquitousItemKey])
        return nil;
    if (!exists)
        return nil;
    mode_t fmt = st->st_mode & S_IFMT;
    BOOL dir = fmt == S_IFDIR, link = fmt == S_IFLNK;
    BOOL package = dir && package_extension([path pathExtension]);
    if ([key isEqualToString:NSURLNameKey] || [key isEqualToString:NSURLLocalizedNameKey])
        return name;
    if ([key isEqualToString:NSURLIsRegularFileKey])
        return BOOLEAN(fmt == S_IFREG);
    if ([key isEqualToString:NSURLIsDirectoryKey])
        return @(dir);
    if ([key isEqualToString:NSURLIsSymbolicLinkKey])
        return @(link);
    if ([key isEqualToString:NSURLIsAliasFileKey])
        return @(link);
    if ([key isEqualToString:NSURLIsVolumeKey])
        return BOOLEAN([path isEqualToString:@"/"]);
    if ([key isEqualToString:NSURLIsPackageKey])
        return @(package);
    if ([key isEqualToString:NSURLIsApplicationKey])
        return BOOLEAN(package && [[path pathExtension] isEqualToString:@"app"]);
    if ([key isEqualToString:NSURLHasHiddenExtensionKey])
        return BOOLEAN(package && [[path pathExtension] isEqualToString:@"app"]);
    if ([key isEqualToString:NSURLIsHiddenKey])
        return BOOLEAN([name hasPrefix:@"."] || (st->st_flags & UF_HIDDEN) != 0);
    if ([key isEqualToString:NSURLIsReadableKey])
        return BOOLEAN(faccessat(AT_FDCWD, [path fileSystemRepresentation], R_OK, AT_SYMLINK_NOFOLLOW) == 0);
    if ([key isEqualToString:NSURLIsWritableKey])
        return BOOLEAN(faccessat(AT_FDCWD, [path fileSystemRepresentation], W_OK, AT_SYMLINK_NOFOLLOW) == 0);
    if ([key isEqualToString:NSURLIsExecutableKey])
        return BOOLEAN(faccessat(AT_FDCWD, [path fileSystemRepresentation], X_OK, AT_SYMLINK_NOFOLLOW) == 0);
    if ([key isEqualToString:NSURLIsUserImmutableKey])
        return BOOLEAN((st->st_flags & UF_IMMUTABLE) != 0);
    if ([key isEqualToString:NSURLIsSystemImmutableKey])
        return BOOLEAN((st->st_flags & SF_IMMUTABLE) != 0);
    if ([key isEqualToString:NSURLIsMountTriggerKey])
        return @NO;
    if ([key isEqualToString:NSURLLabelNumberKey])
        return @(label_of([path fileSystemRepresentation]));
    if ([key isEqualToString:NSURLLocalizedLabelKey]) {
        int label = label_of([path fileSystemRepresentation]);
        return label ? [label_names() objectAtIndex:(NSUInteger)label] : nil;
    }
    if ([key isEqualToString:NSURLLabelColorKey]) {
        int label = label_of([path fileSystemRepresentation]);
        NSArray *colors = label ? [[NSClassFromString(@"NSWorkspace") performSelector:@selector(sharedWorkspace)] performSelector:@selector(fileLabelColors)] : nil;
        return (NSUInteger)label < [colors count] ? [colors objectAtIndex:(NSUInteger)label] : nil;
    }
    if ([key isEqualToString:NSURLTagNamesKey])
        return tags_of([path fileSystemRepresentation]);
    if ([key isEqualToString:NSURLLinkCountKey])
        return @(dir ? 1 : st->st_nlink);
    if ([key isEqualToString:NSURLFileSecurityKey]) {
        extern CFTypeRef _CFFileSecurityCreateFromPath(const char *);  /* (CFFileSecurity_Finch.m) */
        return [(id)_CFFileSecurityCreateFromPath(url.fileSystemRepresentation) autorelease];
    }
    if ([key isEqualToString:NSURLFileSizeKey] || [key isEqualToString:NSURLTotalFileSizeKey])
        return dir ? nil : @(st->st_size);
    if ([key isEqualToString:NSURLFileAllocatedSizeKey] || [key isEqualToString:NSURLTotalFileAllocatedSizeKey])
        return dir ? nil : @(st->st_blocks * 512);
    if ([key isEqualToString:NSURLFileResourceTypeKey]) {
        switch (fmt) {
        case S_IFREG: return NSURLFileResourceTypeRegular;
        case S_IFDIR: return NSURLFileResourceTypeDirectory;
        case S_IFLNK: return NSURLFileResourceTypeSymbolicLink;
        case S_IFIFO: return NSURLFileResourceTypeNamedPipe;
        case S_IFCHR: return NSURLFileResourceTypeCharacterSpecial;
        case S_IFBLK: return NSURLFileResourceTypeBlockSpecial;
        case S_IFSOCK: return NSURLFileResourceTypeSocket;
        default: return NSURLFileResourceTypeUnknown;
        }
    }
    if ([key isEqualToString:NSURLParentDirectoryURLKey]) {
        /* the parent's real path, symbolic links resolved */
        char buf[PATH_MAX];
        NSString *parent = [path stringByDeletingLastPathComponent];
        if (realpath([parent fileSystemRepresentation], buf))
            parent = @(buf);
        return [NSURL fileURLWithPath:parent isDirectory:YES];
    }
    if ([key isEqualToString:NSURLCanonicalPathKey]) {
        char buf[PATH_MAX];
        NSString *parent = [path stringByDeletingLastPathComponent];
        if (realpath([parent fileSystemRepresentation], buf))
            return [@(buf) stringByAppendingPathComponent:name];
        return path;
    }
    if ([key isEqualToString:NSURLCreationDateKey])
        return date_of(st->st_birthtimespec);
    if ([key isEqualToString:NSURLContentModificationDateKey])
        return date_of(st->st_mtimespec);
    if ([key isEqualToString:NSURLAttributeModificationDateKey])
        return date_of(st->st_ctimespec);
    if ([key isEqualToString:NSURLContentAccessDateKey])
        return date_of(st->st_atimespec);
    if ([key isEqualToString:NSURLFileResourceIdentifierKey] || [key isEqualToString:NSURLFileIdentifierKey]) {
        uint64_t ident[2] = {(uint64_t)st->st_dev, (uint64_t)st->st_ino};
        return [key isEqualToString:NSURLFileIdentifierKey] ? (id)@(st->st_ino)
                                                             : [NSData dataWithBytes:ident length:sizeof ident];
    }
    if ([key isEqualToString:NSURLGenerationIdentifierKey])
        return [NSData dataWithBytes:&st->st_gen length:sizeof st->st_gen];
    if ([key isEqualToString:NSURLPreferredIOBlockSizeKey])
        return @(st->st_blksize);
    if ([key hasPrefix:@"NSURLVolume"])
        return volume_value(path, key);
    if ([key isEqualToString:NSURLTypeIdentifierKey] || [key isEqualToString:NSURLLocalizedTypeDescriptionKey]) {
        load_types();
        NSString *uti = nil;
        if (link)
            uti = @"public.symlink";
        else if (type_for_path)
            uti = type_for_path(path, dir, package);
        else
            uti = dir ? (package ? @"com.apple.package" : @"public.folder") : @"public.data";
        if ([key isEqualToString:NSURLTypeIdentifierKey])
            return uti;
        if (link)
            return @"Alias";
        return type_description ? type_description(uti) : nil;
    }
    if ([key isEqualToString:NSURLContentTypeKey]) {
        load_types();
        Class ut = NSClassFromString(@"UTType");
        NSString *uti = value_for_key(url, NSURLTypeIdentifierKey, st, exists);
        return uti && ut ? [ut typeWithIdentifier:uti] : nil;
    }
    return nil;
}

- (BOOL)getResourceValue:(out id *)value forKey:(NSURLResourceKey)key error:(out NSError **)error
{
    if (value)
        *value = nil;
    if (![self isFileURL])
        return YES;
    struct stat st;
    BOOL exists = lstat([self fileSystemRepresentation], &st) == 0;
    if (!exists && !answers_without_file(key)) {
        if (error)
            *error = no_such_file(self);
        return NO;
    }
    if (value)
        *value = value_for_key(self, key, &st, exists);
    return YES;
}

- (NSDictionary<NSURLResourceKey, id> *)resourceValuesForKeys:(NSArray<NSURLResourceKey> *)keys
                                                        error:(NSError **)error
{
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    for (NSURLResourceKey k in keys) {
        id v = nil;
        if (![self getResourceValue:&v forKey:k error:error])
            return nil;
        if (v)
            d[k] = v;
    }
    return d;
}

- (BOOL)setResourceValue:(id)value forKey:(NSURLResourceKey)key error:(NSError **)error
{
    if (![self isFileURL])
        return NO;
    const char *p = [self fileSystemRepresentation];
    struct stat st;
    if (lstat(p, &st) != 0) {
        if (error)
            *error = no_such_file(self);
        return NO;
    }
    if ([key isEqualToString:NSURLIsHiddenKey]) {
        u_int flags = [value boolValue] ? st.st_flags | UF_HIDDEN : st.st_flags & ~UF_HIDDEN;
        return lchflags(p, flags) == 0;
    }
    if ([key isEqualToString:NSURLIsUserImmutableKey]) {
        u_int flags = [value boolValue] ? st.st_flags | UF_IMMUTABLE : st.st_flags & ~UF_IMMUTABLE;
        return lchflags(p, flags) == 0;
    }
    if ([key isEqualToString:NSURLContentModificationDateKey] || [key isEqualToString:NSURLContentAccessDateKey]) {
        NSTimeInterval t = [value timeIntervalSince1970];
        struct timespec ts[2] = {st.st_atimespec, st.st_mtimespec};
        struct timespec now = {(time_t)t, (long)((t - floor(t)) * 1e9)};
        ts[[key isEqualToString:NSURLContentModificationDateKey] ? 1 : 0] = now;
        return utimensat(AT_FDCWD, p, ts, AT_SYMLINK_NOFOLLOW) == 0;
    }
    if ([key isEqualToString:NSURLTagNamesKey] || [key isEqualToString:NSURLLabelNumberKey]) {
        BOOL ok = [key isEqualToString:NSURLTagNamesKey] ? set_tags(p, value) : set_label(p, MAX(0, MIN([value intValue], 7)));
        if (!ok && error)
            *error = posix_failure(self);
        return ok;
    }
    /* Names change by moving; the rest (backup exclusion) have nowhere to go yet. */
    if ([key isEqualToString:NSURLNameKey]) {
        NSString *to = [[[self path] stringByDeletingLastPathComponent] stringByAppendingPathComponent:value];
        return rename(p, [to fileSystemRepresentation]) == 0;
    }
    return YES;
}

- (BOOL)setResourceValues:(NSDictionary<NSURLResourceKey, id> *)values error:(NSError **)error
{
    for (NSURLResourceKey k in values)
        if (![self setResourceValue:values[k] forKey:k error:error])
            return NO;
    return YES;
}

- (void)removeCachedResourceValueForKey:(NSURLResourceKey)key {}
- (void)removeAllCachedResourceValues {}
- (void)setTemporaryResourceValue:(id)value forKey:(NSURLResourceKey)key {}

- (BOOL)checkPromisedItemIsReachableAndReturnError:(NSError **)error
{
    return [self checkResourceIsReachableAndReturnError:error];
}

- (BOOL)getPromisedItemResourceValue:(out id *)value forKey:(NSURLResourceKey)key error:(out NSError **)error
{
    return [self getResourceValue:value forKey:key error:error];
}

/* Security-scoped access: as Apple's, a file URL answers YES and any other NO. */
- (BOOL)startAccessingSecurityScopedResource { return [self isFileURL] && CFURLStartAccessingSecurityScopedResource((CFURLRef)self); }
- (void)stopAccessingSecurityScopedResource { CFURLStopAccessingSecurityScopedResource((CFURLRef)self); }

/* An alias file's target: as Apple's, the item itself is resolved when it's a link (its
   folders aren't), and anything else, missing files included, is returned as it is. */
+ (NSURL *)URLByResolvingAliasFileAtURL:(NSURL *)url options:(NSURLBookmarkResolutionOptions)options error:(NSError **)error
{
    if (![url isFileURL])
        return url;
    char target[PATH_MAX];
    const char *path = [url fileSystemRepresentation];
    ssize_t n = path ? readlink(path, target, sizeof(target) - 1) : -1;
    if (n < 0)
        return url;
    target[n] = 0;
    NSString *t = [[NSFileManager defaultManager] stringWithFileSystemRepresentation:target length:(NSUInteger)n];
    if (![t isAbsolutePath])
        t = [[[url path] stringByDeletingLastPathComponent] stringByAppendingPathComponent:t];
    return [NSURL fileURLWithPath:[t stringByStandardizingPath]];
}

/* The old asynchronous resource loading (NSURLHandle's): the data, delivered to the client
   as Apple's did, now through NSData's reading. */
- (void)loadResourceDataNotifyingClient:(id)client usingCache:(BOOL)shouldUseCache
{
    NSData *data = [NSData dataWithContentsOfURL:self];
    dispatch_async(dispatch_get_main_queue(), ^{
        if (data && [client respondsToSelector:@selector(URLResourceDidFinishLoading:)])
            [client performSelector:@selector(URLResourceDidFinishLoading:) withObject:self];
        else if (!data && [client respondsToSelector:@selector(URLResourceDidCancelLoading:)])
            [client performSelector:@selector(URLResourceDidCancelLoading:) withObject:self];
    });
}

- (NSDictionary *)promisedItemResourceValuesForKeys:(NSArray<NSURLResourceKey> *)keys error:(NSError **)error
{
    return [self resourceValuesForKeys:keys error:error];
}

@end
