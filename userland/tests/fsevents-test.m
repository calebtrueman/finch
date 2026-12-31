/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-fsevents-test: FSEvents (CoreServices) over a temporary folder: what a stream tells of folders and of files,
 * its flags, history, the root, exclusions, one's own changes, and what a private folder keeps to itself. Compare
 * Apple's output with Finch's. What is told is joined by path, as it may come in one part or several.
 *   finch-fsevents-test --whole          in the VM: against fsevents-test.tmpfs.expected (macOS's, without what tmpfs lacks)
 *   finch-fsevents-test DAEMON FEED      on macOS: Finch's has a daemon of the test's own (fsevents-host.h)
 */
#import <CoreServices/CoreServices.h>
#import <Foundation/Foundation.h>
#include "fsevents-host.h"
#include <dlfcn.h>
#include <sys/clonefile.h>
#include <sys/mount.h>
#include <sys/time.h>
#include <sys/xattr.h>

static NSString *base; /* the folder, by its real name */
static NSString *relative; /* and as seen from its volume */

@interface Heard : NSObject {
@public
    NSMutableArray<NSString *> *order;
    NSMutableDictionary<NSString *, NSNumber *> *flags;
    NSMutableDictionary<NSString *, id> *extended;
    int calls;
    BOOL cf, rising;
    FSEventStreamEventId last;
}
@end
@implementation Heard
- (instancetype)init
{
    if ((self = [super init])) {
        order = [NSMutableArray new];
        flags = [NSMutableDictionary new];
        extended = [NSMutableDictionary new];
        rising = YES;
    }
    return self;
}
@end

static void
called(ConstFSEventStreamRef s, void *info, size_t n, void *paths, const FSEventStreamEventFlags fl[], const FSEventStreamEventId ids[])
{
    Heard *h = (__bridge Heard *)info;
    h->calls++;
    for (size_t i = 0; i < n; i++) {
        NSString *p;
        if (h->cf) {
            id x = ((__bridge NSArray *)paths)[i];
            p = [x isKindOfClass:[NSDictionary class]] ? x[(__bridge id)kFSEventStreamEventExtendedDataPathKey] : x;
            if ([x isKindOfClass:[NSDictionary class]] && p)
                h->extended[p] = x;
        } else {
            p = @(((char **)paths)[i]);
        }
        p = p ?: @"(none)";
        if (!h->flags[p])
            [h->order addObject:p];
        h->flags[p] = @(h->flags[p].unsignedIntValue | fl[i]);
        if (ids[i] < h->last)
            h->rising = NO;
        if (ids[i])
            h->last = ids[i];
    }
}

static NSString *
at(NSString *n)
{
    return n.length ? [base stringByAppendingPathComponent:n] : base;
}

static const char *
c_at(NSString *n)
{
    return at(n).fileSystemRepresentation;
}

static void
put(NSString *n, const char *text)
{
    int fd = open(c_at(n), O_CREAT | O_TRUNC | O_WRONLY, 0644);
    write(fd, text, strlen(text));
    close(fd);
}

static void
settle(double t)
{
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:t]];
}

static NSString *
words(unsigned f)
{
    static const struct { unsigned bit; const char *name; } all[] = {
        {1, "MustScan"}, {2, "UserDropped"}, {4, "KernelDropped"}, {8, "Wrapped"}, {0x10, "HistoryDone"}, {0x20, "RootChanged"}, {0x40, "Mount"}, {0x80, "Unmount"},
        {0x100, "Created"}, {0x200, "Removed"}, {0x400, "InodeMeta"}, {0x800, "Renamed"}, {0x1000, "Modified"}, {0x2000, "FinderInfo"}, {0x4000, "Owner"}, {0x8000, "Xattr"},
        {0x10000, "File"}, {0x20000, "Dir"}, {0x40000, "Symlink"}, {0x80000, "Own"}, {0x100000, "Hardlink"}, {0x200000, "LastHardlink"}, {0x400000, "Cloned"},
    };
    NSMutableArray *a = [NSMutableArray array];
    for (size_t i = 0; i < sizeof all / sizeof *all; i++)
        if (f & all[i].bit)
            [a addObject:@(all[i].name)];
    return a.count ? [a componentsJoinedByString:@" "] : @"none";
}

static NSString *
shorter(NSString *p)
{
    if ([p hasPrefix:relative])
        return [@"." stringByAppendingString:[p substringFromIndex:relative.length]];
    return [p hasPrefix:base] ? [@"." stringByAppendingString:[p substringFromIndex:base.length]] : p;
}

/* The kinds of change that a line is about. macOS goes on telling a path's earlier flags with its later ones for a
   while, and marks new files with an attribute of its own; neither is what a line compares. */
enum {
    MADE = kFSEventStreamEventFlagItemCreated, GONE = kFSEventStreamEventFlagItemRemoved, META = kFSEventStreamEventFlagItemInodeMetaMod,
    MOVED = kFSEventStreamEventFlagItemRenamed, WRITTEN = kFSEventStreamEventFlagItemModified, OWNER = kFSEventStreamEventFlagItemChangeOwner,
    ATTRIBUTE = kFSEventStreamEventFlagItemXattrMod, CLONED = kFSEventStreamEventFlagItemCloned, LINK = kFSEventStreamEventFlagItemIsHardlink,
    ALWAYS = 0xff | kFSEventStreamEventFlagItemIsFile | kFSEventStreamEventFlagItemIsDir | kFSEventStreamEventFlagItemIsSymlink | kFSEventStreamEventFlagOwnEvent,
};
static unsigned about = ~0u;

static void
tell(const char *title, Heard *h)
{
    printf("%s:%s\n", title, h->order.count ? "" : " nothing");
    for (NSString *p in [h->order sortedArrayUsingSelector:@selector(compare:)])
        printf("    %s  %s\n", shorter(p).UTF8String, words(h->flags[p].unsignedIntValue & about).UTF8String);
}

static FSEventStreamRef
listen(Heard *h, NSArray *paths, FSEventStreamEventId since, double latency, unsigned flags)
{
    FSEventStreamContext c = {0, (__bridge void *)h, NULL, NULL, NULL};
    h->cf = (flags & kFSEventStreamCreateFlagUseCFTypes) != 0;
    return FSEventStreamCreate(NULL, called, &c, (__bridge CFArrayRef)paths, since, latency, flags);
}

static BOOL
begin(FSEventStreamRef s)
{
    FSEventStreamSetDispatchQueue(s, dispatch_get_main_queue());
    BOOL ok = FSEventStreamStart(s);
    settle(0.3);
    return ok;
}

static void
end(FSEventStreamRef s)
{
    FSEventStreamStop(s);
    FSEventStreamInvalidate(s);
    FSEventStreamRelease(s);
}

/* What a stream with these flags tells of what the block does. */
static Heard *
during(const char *title, NSArray *paths, unsigned flags, unsigned interest, void (^act)(void))
{
    about = interest | ALWAYS;
    Heard *h = [Heard new];
    settle(0.8); /* (what was done before is over) */
    FSEventStreamRef s = listen(h, paths, kFSEventStreamEventIdSinceNow, 0.1, flags);
    if (!s || !begin(s)) {
        printf("%s: doesn't start\n", title);
        return h;
    }
    act();
    settle(1.2);
    FSEventStreamFlushSync(s);
    end(s);
    if (title)
        tell(title, h);
    return h;
}

static void
other(NSString *command) /* by another process */
{
    pid_t pid;
    const char *argv[] = {"sh", "-c", command.UTF8String, NULL};
    posix_spawn(&pid, "/bin/sh", NULL, NULL, (char *const *)argv, environ);
    waitpid(pid, NULL, 0);
}

int
main(int argc, char **argv)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        if (geteuid() == 0) { /* (in the VM: someone from whom a folder can be private) */
            gid_t groups[] = {20, 12};
            setenv("TMPDIR", "/tmp", 1);
            setgroups(2, groups);
            setgid(20);
            setuid(501);
        }
        char real[PATH_MAX];
        NSString *made = [NSTemporaryDirectory() stringByAppendingPathComponent:@"finch-fsevents-test"];
        [NSFileManager.defaultManager removeItemAtPath:made error:NULL]; /* (of one that was stopped) */
        mkdir(made.fileSystemRepresentation, 0755);
        realpath(made.fileSystemRepresentation, real);
        base = @(real);
        /* (/private/tmp may be a volume of its own; macOS's, on the data volume, has its place in / by a firmlink) */
        struct statfs volume;
        size_t mount = statfs(real, &volume) == 0 ? strlen(volume.f_mntonname) : 0;
        relative = [base substringFromIndex:mount > 1 && !strncmp(real, volume.f_mntonname, mount) && real[mount] == '/' ? mount + 1 : 1];
        Dl_info ours;
        dladdr((void *)FSEventStreamStart, &ours);
        fprintf(stderr, "FSEvents from %s\n", ours.dli_fname);
        if (strstr(ours.dli_fname, "build/root") && argc > 2 && !fsevents_host(argv[1], argv[2], real)) {
            printf("no fseventsd\n");
            return 1;
        }
        enum { FILES = kFSEventStreamCreateFlagFileEvents, ROOT = kFSEventStreamCreateFlagWatchRoot, CF = kFSEventStreamCreateFlagUseCFTypes };

        printf("-- folders\n");
        mkdir(c_at(@"sub"), 0755);
        mkdir(c_at(@"sub/deep"), 0755);
        during("files in three folders", @[ base ], 0, ~0u, ^{ put(@"a", "1"); put(@"sub/b", "2"); put(@"sub/deep/c", "3"); });
        during("a change, and one deleted", @[ base ], 0, ~0u, ^{ put(@"sub/deep/c", "33"); unlink(c_at(@"sub/b")); });
        during("a new folder", @[ base ], 0, ~0u, ^{ mkdir(c_at(@"new"), 0755); });
        during("a folder renamed", @[ base ], 0, ~0u, ^{ rename(c_at(@"new"), c_at(@"sub/newer")); });
        during("a folder deleted", @[ base ], 0, ~0u, ^{ rmdir(c_at(@"sub/newer")); });
        during("only its own folder", @[ at(@"sub/deep") ], 0, ~0u, ^{ put(@"a", "2"); put(@"sub/deep/d", "4"); });
        during("two that overlap", @[ base, at(@"sub") ], 0, ~0u, ^{ put(@"sub/b", "2"); });

        printf("-- files\n");
        during("created", @[ base ], FILES, MADE | WRITTEN, ^{ put(@"one", "1"); });
        during("written", @[ base ], FILES, WRITTEN, ^{ put(@"one", "22"); });
        during("mode", @[ base ], FILES, OWNER, ^{ chmod(c_at(@"one"), 0600); });
        during("times", @[ base ], FILES, META, ^{ utimes(c_at(@"one"), NULL); });
        during("group", @[ base ], FILES, OWNER, ^{ chown(c_at(@"one"), -1, 12) /* everyone */; });
        during("an attribute", @[ base ], FILES, ATTRIBUTE, ^{ setxattr(c_at(@"one"), "org.finch.test", "x", 1, 0, 0); });
        during("it's removed", @[ base ], FILES, ATTRIBUTE, ^{ removexattr(c_at(@"one"), "org.finch.test", 0); });
        during("Finder information", @[ base ], FILES, ATTRIBUTE, ^{ char fi[32] = "TEXTttxt"; setxattr(c_at(@"one"), XATTR_FINDERINFO_NAME, fi, 32, 0, 0); });
        during("flags", @[ base ], FILES, META, ^{ chflags(c_at(@"one"), UF_HIDDEN); });
        during("renamed", @[ base ], FILES, MOVED, ^{ rename(c_at(@"one"), c_at(@"sub/two")); });
        during("moved away", @[ at(@"sub") ], FILES, MOVED, ^{ rename(c_at(@"sub/two"), c_at(@"two")); });
        during("moved in", @[ at(@"sub") ], FILES, MOVED, ^{ rename(c_at(@"two"), c_at(@"sub/two")); });
        during("over another", @[ base ], FILES, MOVED, ^{ rename(c_at(@"a"), c_at(@"sub/two")); });
        put(@"left", "l");
        put(@"right", "r");
        during("exchanged", @[ base ], FILES, MOVED, ^{ renamex_np(c_at(@"left"), c_at(@"right"), RENAME_SWAP); });
        during("cloned", @[ base ], FILES, MADE | CLONED, ^{ clonefile(c_at(@"left"), c_at(@"clone"), 0); });
        during("linked", @[ base ], FILES, MADE | META | LINK, ^{ link(c_at(@"left"), c_at(@"link")); });
        during("one link gone", @[ base ], FILES, GONE | LINK, ^{ unlink(c_at(@"link")); });
        during("a symbolic link", @[ base ], FILES, MADE, ^{ symlink("left", c_at(@"symbolic")); });
        during("deleted", @[ base ], FILES, GONE, ^{ unlink(c_at(@"right")); unlink(c_at(@"symbolic")); });
        during("a folder made, renamed and deleted", @[ base ], FILES, MADE | MOVED | GONE, ^{ mkdir(c_at(@"box"), 0755); rename(c_at(@"box"), c_at(@"crate")); rmdir(c_at(@"crate")); });
        during("a file made and deleted", @[ base ], FILES, MADE | GONE, ^{ put(@"brief", "b"); unlink(c_at(@"brief")); });

        printf("-- as CF objects\n");
        Heard *h = during("paths", @[ base ], CF | FILES, WRITTEN, ^{ put(@"left", "l2"); });
        h = during("with more", @[ base ], CF | FILES | kFSEventStreamCreateFlagUseExtendedData, WRITTEN, ^{ put(@"left", "l33"); });
        struct stat st;
        stat(c_at(@"left"), &st);
        id x = h->extended[at(@"left")];
        printf("its keys: %s; the file's number: %d\n", [[[x allKeys] sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@" "].UTF8String,
               [x[(__bridge id)kFSEventStreamEventExtendedFileIDKey] unsignedLongLongValue] == st.st_ino);
        Heard *none = [Heard new];
        FSEventStreamRef s = listen(none, @[ base ], kFSEventStreamEventIdSinceNow, 0.1, kFSEventStreamCreateFlagUseExtendedData);
        printf("more without CF types: %s\n", s ? "a stream" : "none");
        if (s)
            FSEventStreamRelease(s);

        printf("-- the root\n");
        NSString *root = at(@"root");
        mkdir(c_at(@"root"), 0755);
        during("renamed", @[ root ], ROOT, 0, ^{ rename(c_at(@"root"), c_at(@"elsewhere")); });
        during("comes", @[ root ], ROOT, 0, ^{ rename(c_at(@"elsewhere"), c_at(@"root")); });
        during("without asking", @[ root ], 0, 0, ^{ rename(c_at(@"root"), c_at(@"elsewhere")); rename(c_at(@"elsewhere"), c_at(@"root")); });
        during("deleted", @[ root ], ROOT | FILES, 0, ^{ rmdir(c_at(@"root")); });
        during("made, and used", @[ root ], ROOT | FILES, MADE, ^{ mkdir(c_at(@"root"), 0755); settle(0.5); put(@"root/x", "x"); });
        mkdir(c_at(@"root/in"), 0755);
        during("its folder renamed", @[ at(@"root/in") ], ROOT, 0, ^{ rename(c_at(@"root"), c_at(@"elsewhere")); });
        rename(c_at(@"elsewhere"), c_at(@"root"));

        printf("-- by other names\n");
        symlink("sub", c_at(@"alias"));
        during("through a link", @[ at(@"alias") ], FILES, MADE | WRITTEN, ^{ put(@"sub/by-link", "x"); });
        during("with a slash", @[ [at(@"sub") stringByAppendingString:@"/"] ], FILES, WRITTEN, ^{ put(@"sub/by-link", "yy"); });
        during("in capitals", @[ at(@"SUB") ], FILES, WRITTEN, ^{ put(@"sub/by-link", "zzz"); });
        during("one file", @[ at(@"left") ], FILES, WRITTEN, ^{ put(@"left", "l444"); put(@"clone", "c"); });
        during("one file, without files", @[ at(@"left") ], 0, ~0u, ^{ put(@"left", "l5"); });

        printf("-- history\n");
        settle(1);
        FSEventStreamEventId then = FSEventsGetCurrentEventId();
        put(@"past", "p");
        unlink(c_at(@"clone"));
        put(@"sub/past", "p");
        settle(1.5);
        FSEventStreamEventId now = FSEventsGetCurrentEventId();
        printf("the number rises: %d\n", now > then);
        h = [Heard new];
        s = listen(h, @[ base ], then, 0.1, FILES);
        begin(s);
        settle(1.5);
        put(@"present", "p");
        settle(1);
        about = MADE | GONE | ALWAYS;
        tell("files since then", h);
        printf("the latest is the stream's %d\n", FSEventStreamGetLatestEventId(s) == h->last);
        end(s);
        h = [Heard new];
        s = listen(h, @[ base ], then, 0.1, 0);
        begin(s);
        settle(1.5);
        end(s);
        tell("folders since then", h);
        h = [Heard new];
        s = listen(h, @[ base ], now, 0.1, FILES);
        begin(s);
        settle(1.5);
        end(s);
        about = MADE | GONE | ALWAYS;
        tell("since the second number", h);

        if (argc > 1 && !strcmp(argv[1], "--whole")) { /* (who did something is only known from the kernel itself) */
        printf("-- one's own\n");
        during("not told", @[ base ], FILES | kFSEventStreamCreateFlagIgnoreSelf, MADE | WRITTEN, ^{ put(@"mine", "m"); other([NSString stringWithFormat:@"echo x > '%@'", at(@"theirs")]); });
        during("marked", @[ base ], FILES | kFSEventStreamCreateFlagMarkSelf, WRITTEN, ^{ put(@"mine", "m2"); other([NSString stringWithFormat:@"echo xx > '%@'", at(@"theirs")]); });

        }

        printf("-- left out\n");
        mkdir(c_at(@"quiet"), 0755);
        settle(0.8);
        h = [Heard new];
        s = listen(h, @[ base ], kFSEventStreamEventIdSinceNow, 0.1, FILES);
        printf("said %d", FSEventStreamSetExclusionPaths(s, (__bridge CFArrayRef) @[ at(@"quiet") ]));
        NSMutableArray *many = [NSMutableArray array];
        for (int i = 0; i < 9; i++)
            [many addObject:at([NSString stringWithFormat:@"q%d", i])];
        FSEventStreamRef more = listen([Heard new], @[ base ], kFSEventStreamEventIdSinceNow, 0.1, FILES);
        printf(", nine %d\n", FSEventStreamSetExclusionPaths(more, (__bridge CFArrayRef)many));
        FSEventStreamRelease(more);
        begin(s);
        put(@"quiet/a", "a");
        put(@"quieter", "a");
        settle(1.2);
        end(s);
        about = MADE | ALWAYS;
        tell("but the rest", h);

        printf("-- private\n");
        mkdir(c_at(@"private"), 0755);
        put(@"private/seen", "s");
        __block int fd = open(c_at(@"private/seen"), O_WRONLY); /* (a change is told when the file is closed) */
        during("while it's open", @[ base ], FILES, WRITTEN, ^{ write(fd, "tt", 2); close(fd); });
        fd = open(c_at(@"private/seen"), O_WRONLY);
        chmod(c_at(@"private"), 0);
        during("while it's shut", @[ base ], FILES, WRITTEN, ^{ write(fd, "uuu", 3); close(fd); });
        during("the folder itself", @[ base ], FILES, OWNER, ^{ chmod(c_at(@"private"), 0755); });

        printf("-- when\n");
        h = [Heard new];
        s = listen(h, @[ base ], kFSEventStreamEventIdSinceNow, 2, FILES);
        settle(0.8);
        begin(s);
        settle(2.5);
        put(@"slow", "1");
        settle(0.6);
        int early = h->calls;
        settle(2.5);
        printf("after two seconds: %d, then %d\n", early, h->calls > 0);
        end(s);
        h = [Heard new];
        s = listen(h, @[ base ], kFSEventStreamEventIdSinceNow, 2, FILES | kFSEventStreamCreateFlagNoDefer);
        begin(s);
        settle(2.5);
        put(@"slow", "2");
        settle(0.8);
        early = h->calls;
        put(@"slow", "3");
        settle(0.6);
        int held = h->calls;
        settle(2.5);
        printf("at once: %d, the next one waits: %d, and comes: %d\n", early, held == early, h->calls > early);
        end(s);
        h = [Heard new];
        s = listen(h, @[ base ], kFSEventStreamEventIdSinceNow, 30, FILES);
        begin(s);
        put(@"slow", "4"); /* (this comes at once, as nothing did for so long) */
        settle(0.5);
        end(s);

        printf("-- the stream\n");
        h = [Heard new];
        s = listen(h, @[ base ], kFSEventStreamEventIdSinceNow, 0.1, 0);
        printf("paths %s, device %d", [(NSArray *)CFBridgingRelease(FSEventStreamCopyPathsBeingWatched(s)) isEqual:@[ base ]] ? "the same" : "others", FSEventStreamGetDeviceBeingWatched(s));
        NSString *d = CFBridgingRelease(FSEventStreamCopyDescription(s));
        printf(", says its paths %d\n", [d containsString:base]);
        FSEventStreamScheduleWithRunLoop(s, CFRunLoopGetCurrent(), kCFRunLoopDefaultMode);
        printf("on a run loop: starts %d", FSEventStreamStart(s));
        settle(0.3);
        put(@"loop", "l");
        settle(1);
        printf(", hears %d\n", h->calls > 0);
        FSEventStreamStop(s);
        h->calls = 0;
        put(@"loop", "l2");
        settle(0.8);
        printf("stopped: %d", h->calls);
        printf(", starts again %d", FSEventStreamStart(s));
        settle(1);
        printf(", and hears what was missed %d\n", h->calls > 0);
        end(s);

        stat(base.fileSystemRepresentation, &st);
        printf("-- the volume\n");
        CFUUIDRef u = FSEventsCopyUUIDForDevice(st.st_dev), v = FSEventsCopyUUIDForDevice(st.st_dev);
        printf("its number: %d, the same: %d; of no volume: %d\n", u != NULL, u && v && CFEqual(u, v), FSEventsCopyUUIDForDevice(0x7fffffff) != NULL);
        h = [Heard new];
        FSEventStreamContext c = {0, (__bridge void *)h, NULL, NULL, NULL};
        s = FSEventStreamCreateRelativeToDevice(NULL, called, &c, st.st_dev, (__bridge CFArrayRef) @[ relative ], kFSEventStreamEventIdSinceNow, 0.1, FILES);
        printf("of the device %d", s && FSEventStreamGetDeviceBeingWatched(s) == st.st_dev);
        printf(", starts %d\n", begin(s));
        put(@"left", "dev");
        settle(1.2);
        end(s);
        about = WRITTEN | ALWAYS;
        tell("by the volume's paths", h);
        [NSFileManager.defaultManager removeItemAtPath:base error:NULL];
    }
    return 0;
}
