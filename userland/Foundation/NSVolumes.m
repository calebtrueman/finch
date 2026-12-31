/*
 * Copyright (c) 2026 The Finch Project contributors.
 * SPDX-License-Identifier: MIT OR Apache-2.0
 *
 * What NSFileManager and NSURL do with volumes: each one's own Trash, unmounting and ejecting,
 * and what kind of disk it's on (docs/design/FOUNDATION.md). Disks are DiskArbitration's, which is
 * loaded when it's first needed, as it's above Foundation.
 */
#import <Foundation/Foundation.h>
#include <dispatch/dispatch.h>
#include <dlfcn.h>
#include <errno.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <unistd.h>

#include "Foundation_Finch.h"

#pragma mark - The Trash

static BOOL
is_folder(const char *path, struct stat *st)
{
    return lstat(path, st) == 0 && S_ISDIR(st->st_mode);
}

/* The folder an item is thrown into: the user's own, or on another volume that volume's
   `.Trashes/UID`, which only they can look into. nil when there's none, and none can be made. */
NSString *
_FinchTrashFor(NSString *path, BOOL create)
{
    NSString *home = [NSHomeDirectory() stringByAppendingPathComponent:@".Trash"];
    struct stat item, at_home, st;
    struct statfs fs;
    /* (a link is thrown away itself, so where it is counts, not where it leads) */
    const char *there = [path fileSystemRepresentation];
    if (stat([NSHomeDirectory() fileSystemRepresentation], &at_home) != 0 || lstat(there, &item) != 0 || item.st_dev == at_home.st_dev) {
        if (create)
            [[NSFileManager defaultManager] createDirectoryAtPath:home withIntermediateDirectories:YES attributes:nil error:NULL];
        return home;
    }
    if (S_ISLNK(item.st_mode))
        there = [[path stringByDeletingLastPathComponent] fileSystemRepresentation];
    if (statfs(there, &fs) != 0 || (fs.f_flags & MNT_ROOTFS))
        return home; /* (the system's own volume, and what is joined to it) */
    NSString *shared = [@(fs.f_mntonname) stringByAppendingPathComponent:@".Trashes"];
    NSString *mine = [shared stringByAppendingPathComponent:[NSString stringWithFormat:@"%u", getuid()]];
    const char *s = [shared fileSystemRepresentation], *m = [mine fileSystemRepresentation];
    if (!is_folder(s, &st)) {
        if (!create || mkdir(s, 0700) != 0)
            return nil;
        chmod(s, 01333); /* everyone has their own in it, and sees no other's */
    }
    if (!is_folder(m, &st) && (!create || mkdir(m, 0700) != 0))
        return nil;
    /* (one that someone else has prepared isn't used) */
    return is_folder(m, &st) && (st.st_uid == getuid() || (fs.f_flags & MNT_IGNORE_OWNERSHIP)) ? mine : nil;
}

#pragma mark - Disks

typedef const struct __DASession *Session;
typedef const struct __DADisk *Disk;
typedef const struct __DADissenter *Dissenter;
typedef void (*Answer)(Disk, Dissenter, void *);

static struct {
    Session (*session)(CFAllocatorRef);
    void (*queue)(Session, dispatch_queue_t);
    Disk (*volume)(CFAllocatorRef, Session, CFURLRef);
    Disk (*whole)(Disk);
    CFDictionaryRef (*describe)(Disk);
    const char *(*name)(Disk);
    void (*unmount)(Disk, uint32_t, Answer, void *);
    void (*eject)(Disk, uint32_t, Answer, void *);
    int (*status)(Dissenter);
    CFStringRef (*why)(Dissenter);
    pid_t (*dissenter)(Dissenter);
} da;

static BOOL
disks(void)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *h = dlopen("/System/Library/Frameworks/DiskArbitration.framework/DiskArbitration", RTLD_LAZY);
        if (!h)
            return;
        da.queue = dlsym(h, "DASessionSetDispatchQueue");
        da.volume = dlsym(h, "DADiskCreateFromVolumePath");
        da.whole = dlsym(h, "DADiskCopyWholeDisk");
        da.describe = dlsym(h, "DADiskCopyDescription");
        da.name = dlsym(h, "DADiskGetBSDName");
        da.unmount = dlsym(h, "DADiskUnmount");
        da.eject = dlsym(h, "DADiskEject");
        da.status = dlsym(h, "DADissenterGetStatus");
        da.why = dlsym(h, "DADissenterGetStatusString");
        da.dissenter = dlsym(h, "DADissenterGetProcessID");
        if (da.queue && da.volume && da.whole && da.describe && da.name && da.unmount && da.eject && da.status && da.why)
            da.session = dlsym(h, "DASessionCreate");
    });
    return da.session != NULL;
}

/* YES, NO, or nil when nothing is known: a disk's "DAMediaEjectable" and the like. */
NSNumber *
_FinchVolumeSays(NSString *mount, NSString *key)
{
    if (!disks())
        return nil;
    Session s = da.session(NULL);
    Disk d = s ? da.volume(NULL, s, (CFURLRef)[NSURL fileURLWithPath:mount isDirectory:YES]) : NULL;
    NSDictionary *about = d ? [(NSDictionary *)da.describe(d) autorelease] : nil;
    NSNumber *n = [[about[key] retain] autorelease];
    if (d)
        CFRelease(d);
    if (s)
        CFRelease(s);
    return n;
}

@interface FinchUnmount : NSObject {
@public
    NSURL *_url;
    void (^_done)(NSError *);
    Session _session;
    Disk _volume, _whole;
    BOOL _ejects;
    NSString *_step;
    char _path[MAXPATHLEN];
    int _code; /* (why there is no path) */
    dispatch_queue_t _queue;
}
@end

@implementation FinchUnmount
- (void)dealloc
{
    [_url release];
    [_done release];
    if (_volume) CFRelease(_volume);
    if (_whole) CFRelease(_whole);
    if (_session) CFRelease(_session);
    dispatch_release(_queue);
    [super dealloc];
}

/* (called on its queue, once) */
- (void)finish:(Dissenter)no
{
    NSError *e = nil;
    if (no) {
        int status = da.status(no);
        NSString *why = (NSString *)da.why(no);
        BOOL unixly = (status & 0xffffc000) == (int)(0x3u << 14); /* unix_err */
        NSString *text = unixly ? [NSString stringWithFormat:@"(os/unix) %s", strerror(status & 0x3fff)] : why;
        BOOL busy = (unixly && (status & 0x3fff) == EBUSY) || (uint32_t)status == 0xf8da0002; /* kDAReturnBusy */
        NSMutableDictionary *info = [NSMutableDictionary dictionaryWithObject:_url forKey:NSURLErrorKey];
        info[NSDebugDescriptionErrorKey] = [NSString stringWithFormat:@"%@(%s) had dissenter", _step, da.name(_volume) ?: "?"];
        info[NSUnderlyingErrorKey] = [NSError errorWithDomain:NSMachErrorDomain code:status userInfo:text ? @{NSDebugDescriptionErrorKey : text} : nil];
        pid_t pid = da.dissenter ? da.dissenter(no) : 0;
        /* (a request that is refused before anyone is asked has this program's own number) */
        if (pid > 0 && (pid != getpid() || busy || (uint32_t)status == 0xf8da0008 /* kDAReturnNotPermitted */))
            info[NSFileManagerUnmountDissentingProcessIdentifierErrorKey] = @(pid);
        e = [NSError errorWithDomain:NSCocoaErrorDomain code:busy ? NSFileManagerUnmountBusyError : NSFileManagerUnmountUnknownError userInfo:info];
    }
    da.queue(_session, NULL);
    if (_done)
        _done(e);
}

/* What is on no disk: a server's, or one in memory. */
- (void)unmountPlainly
{
    int e = _code ?: unmount(_path, 0) != 0 ? errno : 0;
    NSError *error = nil;
    if (e)
        error = [NSError errorWithDomain:NSCocoaErrorDomain code:e == EBUSY ? NSFileManagerUnmountBusyError : NSFileManagerUnmountUnknownError
                                userInfo:@{NSURLErrorKey : _url ?: [NSURL fileURLWithPath:@"/"],
                                           NSUnderlyingErrorKey : [NSError errorWithDomain:NSPOSIXErrorDomain code:e userInfo:nil]}];
    if (_session)
        da.queue(_session, NULL);
    if (_done)
        _done(error);
}

static void
ejected(Disk d, Dissenter no, void *context)
{
    FinchUnmount *u = context;
    [u finish:no];
    [u release];
}

static void
unmounted(Disk d, Dissenter no, void *context)
{
    FinchUnmount *u = context;
    uint32_t status = no ? (uint32_t)da.status(no) : 0;
    if (status == 0xf8da0003 || status == 0xf8da0006) { /* kDAReturnBadArgument, NotFound: the disk service doesn't know it */
        [u unmountPlainly];
        [u release];
        return;
    }
    if (no || !u->_ejects) {
        [u finish:no];
        [u release];
        return;
    }
    u->_step = @"DADiskEject";
    da.eject(u->_whole, 0, ejected, u);
}
@end

void
_FinchUnmountVolume(NSURL *url, BOOL eject, void (^done)(NSError *))
{
    struct statfs fs;
    int code = url.isFileURL && statfs([url fileSystemRepresentation], &fs) == 0 ? 0 : errno ?: EINVAL;
    dispatch_queue_t q = dispatch_queue_create("org.finch.Foundation.unmount", DISPATCH_QUEUE_SERIAL);
    FinchUnmount *u = [[FinchUnmount alloc] init];
    u->_queue = q;
    u->_url = [url copy];
    u->_done = [done copy];
    u->_step = @"DADiskUnmount";
    u->_code = code;
    if (!code)
        strlcpy(u->_path, fs.f_mntonname, sizeof u->_path);
    if (!code && disks()) {
        u->_session = da.session(NULL);
        u->_volume = u->_session ? da.volume(NULL, u->_session, (CFURLRef)[NSURL fileURLWithPath:@(fs.f_mntonname) isDirectory:YES]) : NULL;
        u->_whole = u->_volume ? da.whole(u->_volume) : NULL;
    }
    if (u->_volume) {
        u->_ejects = eject && u->_whole;
        da.queue(u->_session, q);
        /* (all of the disk's volumes go when it is ejected) */
        da.unmount(u->_ejects ? u->_whole : u->_volume, u->_ejects ? 1 /* kDADiskUnmountOptionWhole */ : 0, unmounted, u);
        return;
    }
    dispatch_async(q, ^{
        [u unmountPlainly];
        [u release];
    });
}
