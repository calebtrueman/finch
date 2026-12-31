/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Copying, moving and the Trash, one piece of work after the other on a queue of its own, and
 * undoing them. Nothing is ever written over: a copy grows under a hidden name beside its place
 * and gets its own when it's whole, and what it replaces goes to the Trash first.
 */
#import "Files.h"
#include <copyfile.h>
#include <fcntl.h>
#include <fts.h>
#include <stdatomic.h>
#include <sys/stat.h>
#include <sys/xattr.h>
#include <unistd.h>

/* On an item in the Trash: the path it had. */
#define PUT_BACK "org.finch.files.put-back"

@implementation Change
+ (instancetype)from:(NSURL *)from to:(NSURL *)to
{
    Change *c = [self new];
    c.from = from;
    c.to = to;
    return c;
}
+ (instancetype)tagsOf:(NSURL *)item from:(NSArray<NSString *> *)was to:(NSArray<NSString *> *)is
{
    Change *c = [self from:item to:item];
    c.was = was;
    c.is = is;
    return c;
}
@end

static BOOL
exists(NSURL *u)
{
    struct stat st;
    return lstat(u.fileSystemRepresentation, &st) == 0;
}

static NSError *
failure(int code, NSURL *item, NSString *text)
{
    NSMutableDictionary *info = [@{NSURLErrorKey : item} mutableCopy];
    if (text)
        info[NSLocalizedDescriptionKey] = text;
    else
        info[NSLocalizedDescriptionKey] = [NSString stringWithFormat:@"“%@”: %s.", shown_name(item), strerror(code)];
    return [NSError errorWithDomain:NSPOSIXErrorDomain code:code userInfo:info];
}

/* A name beside others that nothing has: "a 2.txt", or "a copy.txt" for a copy next to its original. */
static NSURL *
free_name(NSURL *folder, NSString *name, BOOL copy)
{
    NSString *ext = name.pathExtension, *stem = name.stringByDeletingPathExtension;
    if (!stem.length || [ext containsString:@" "]) { /* (".profile", "Mr. Brown": no extension) */
        stem = name;
        ext = @"";
    }
    NSString *tail = @"";
    if (copy) {
        NSRange r = [stem rangeOfString:@" copy( [0-9]+)?$" options:NSRegularExpressionSearch];
        if (r.length)
            stem = [stem substringToIndex:r.location];
        tail = @" copy";
    }
    for (int i = copy ? 1 : 2;; i++) {
        NSString *n = i == 1 ? [stem stringByAppendingString:tail] : [NSString stringWithFormat:@"%@%@ %d", stem, tail, i];
        NSURL *u = [folder URLByAppendingPathComponent:ext.length ? [n stringByAppendingPathExtension:ext] : n];
        if (!exists(u))
            return u;
    }
}

/* Whether a folder is an item, or in it, by whatever names. */
static BOOL
is_within(NSURL *folder, NSURL *item)
{
    char real[PATH_MAX];
    if (!realpath(folder.fileSystemRepresentation, real))
        return NO;
    NSURL *u = [NSURL fileURLWithFileSystemRepresentation:real isDirectory:YES relativeToURL:nil];
    for (;; u = u.URLByDeletingLastPathComponent) {
        if (same_file(u, item))
            return YES;
        if (u.path.length <= 1)
            return NO;
    }
}

/* A rename that never replaces anything. 0, or an errno. */
static int
rename_only(NSURL *from, NSURL *to)
{
    const char *a = from.fileSystemRepresentation, *b = to.fileSystemRepresentation;
    if (same_file(from, to)) /* only the letters' case changes */
        return rename(a, b) ? errno : 0;
    if (renamex_np(a, b, RENAME_EXCL) == 0)
        return 0;
    if (errno != ENOTSUP && errno != EINVAL)
        return errno;
    if (exists(to))
        return EEXIST;
    return rename(a, b) ? errno : 0;
}

NSURL *
put_back_place(NSURL *item)
{
    char path[PATH_MAX];
    ssize_t n = getxattr(item.fileSystemRepresentation, PUT_BACK, path, sizeof path - 1, 0, XATTR_NOFOLLOW);
    if (n <= 0)
        return nil;
    path[n] = 0;
    /* (on another volume it's the way from its root, as that may be mounted elsewhere the next time) */
    NSURL *root = path[0] == '/' ? nil : volume_of(item);
    if (path[0] != '/')
        return root ? [root URLByAppendingPathComponent:@(path) isDirectory:NO] : nil;
    return [NSURL fileURLWithFileSystemRepresentation:path isDirectory:NO relativeToURL:nil];
}

Change *
rename_item(NSURL *item, NSString *shownName, NSError **error)
{
    NSString *name = disk_name(shownName);
    if ([item.pathExtension.lowercaseString isEqualToString:@"app"] && ![name.pathExtension.lowercaseString isEqualToString:@"app"])
        name = [name stringByAppendingPathExtension:item.pathExtension]; /* (it isn't shown) */
    NSURL *to = [item.URLByDeletingLastPathComponent URLByAppendingPathComponent:name];
    NSString *no = nil;
    if ([name isEqualToString:@"."] || [name isEqualToString:@".."])
        no = [NSString stringWithFormat:@"“%@” can’t be a name.", shownName];
    int e = no ? EINVAL : rename_only(item, to);
    if (e == EEXIST)
        no = [NSString stringWithFormat:@"The name “%@” is taken.", shownName];
    if (e && error)
        *error = failure(e, item, no);
    return e ? nil : [Change from:item to:to];
}

Change *
new_folder(NSURL *in, NSError **error)
{
    NSURL *u = [in URLByAppendingPathComponent:@"New Folder"];
    if (exists(u))
        u = free_name(in, @"New Folder", NO);
    if (![NSFileManager.defaultManager createDirectoryAtURL:u withIntermediateDirectories:NO attributes:nil error:error])
        return nil;
    return [Change from:nil to:u];
}

#pragma mark - Copies that are cut short

/*
 * The hidden name a copy grows under is noted, in a file of that name that says where, and that is locked
 * for as long as someone works on it. A note without a lock is a copy whose app is gone.
 */
#define GROWING @".Files-"

static NSURL *
notes(void)
{
    NSURL *caches = [NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
    return [caches URLByAppendingPathComponent:@"org.finch.Files/Unfinished" isDirectory:YES];
}

static int
note(NSURL *growing)
{
    NSURL *in = notes();
    [NSFileManager.defaultManager createDirectoryAtURL:in withIntermediateDirectories:YES attributes:nil error:NULL];
    int fd = open([in URLByAppendingPathComponent:growing.lastPathComponent].fileSystemRepresentation, O_CREAT | O_EXCL | O_WRONLY | O_EXLOCK | O_CLOEXEC, 0600);
    const char *path = growing.fileSystemRepresentation;
    if (fd >= 0)
        write(fd, path, strlen(path));
    return fd; /* (without a note the copy is made all the same) */
}

static void
note_over(int fd, NSURL *growing)
{
    if (fd < 0)
        return;
    if (!exists(growing)) /* (one that wouldn't go is tried again another time) */
        unlink([notes() URLByAppendingPathComponent:growing.lastPathComponent].fileSystemRepresentation);
    close(fd);
}

/* An app that was just killed has its locks a little longer than its windows, so what is locked is looked at again. */
static void
clear_unfinished_after(int seconds)
{
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, seconds * NSEC_PER_SEC), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        BOOL locked = NO;
        for (NSURL *n in [NSFileManager.defaultManager contentsOfDirectoryAtURL:notes() includingPropertiesForKeys:nil options:0 error:NULL]) {
            NSString *name = n.lastPathComponent;
            int fd = [name hasPrefix:GROWING] ? open(n.fileSystemRepresentation, O_RDONLY | O_EXLOCK | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC) : -1;
            if (fd < 0) {
                locked |= errno == EWOULDBLOCK && [name hasPrefix:GROWING];
                continue; /* it is being worked on */
            }
            char path[PATH_MAX];
            ssize_t length = read(fd, path, sizeof path - 1);
            path[MAX(length, 0)] = 0;
            NSURL *left = path[0] == '/' ? [NSURL fileURLWithFileSystemRepresentation:path isDirectory:NO relativeToURL:nil] : nil;
            BOOL ours = left && [left.lastPathComponent isEqualToString:name];
            if (ours && exists(left))
                [NSFileManager.defaultManager removeItemAtURL:left error:NULL];
            /* (what is on a volume that isn't here now waits for it) */
            if (!ours || (exists(left.URLByDeletingLastPathComponent) && !exists(left)))
                unlink(n.fileSystemRepresentation);
            close(fd);
        }
        if (locked && seconds < 32)
            clear_unfinished_after(seconds ? seconds * 2 : 1);
    });
}

void
clear_unfinished(void)
{
    clear_unfinished_after(0);
}

#pragma mark - Work

@implementation Work {
    NSArray<Change *> *_moves; /* to: nil is the Trash */
    NSURL *_folder;            /* or into this */
    NSMutableArray<Change *> *_did;
    NSMutableArray<NSURL *> *_now;
    NSMutableArray<NSError *> *_failed;
    atomic_bool _stop;
    BOOL _over, _always;
    WorkChoice _choice;
    /* told to the main thread */
    NSString *_name;
    long long _total, _copied, _inFile;
    NSTimeInterval _told;
}

static dispatch_queue_t
work_queue(void)
{
    static dispatch_queue_t q;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ q = dispatch_queue_create("org.finch.Files.work", DISPATCH_QUEUE_SERIAL); });
    return q;
}

+ (Work *)kind:(WorkKind)kind items:(NSArray<NSURL *> *)items to:(NSURL *)folder
{
    Work *w = [self new];
    NSMutableArray *moves = [NSMutableArray array];
    for (NSURL *u in items)
        [moves addObject:[Change from:u to:nil]];
    w->_kind = kind;
    w->_moves = moves;
    w->_folder = folder;
    return w;
}

+ (Work *)moves:(NSArray<Change *> *)moves
{
    Work *w = [self new];
    w->_kind = WorkMove;
    w->_moves = moves;
    return w;
}

- (instancetype)init
{
    if ((self = [super init])) {
        _did = [NSMutableArray array];
        _now = [NSMutableArray array];
        _failed = [NSMutableArray array];
        _name = @"";
    }
    return self;
}

- (NSArray *)done { return _did; }
- (NSArray *)results { return _now; }
- (NSArray *)errors { return _failed; }
- (BOOL)stopped { return atomic_load(&_stop); }
- (void)stop { atomic_store(&_stop, true); }

- (NSString *)title
{
    @synchronized(self) {
        NSString *verb = _kind == WorkCopy ? @"Copying" : @"Moving";
        return _name.length ? [NSString stringWithFormat:@"%@ “%@”", verb, _name] : [verb stringByAppendingString:@"…"];
    }
}

- (double)fraction
{
    @synchronized(self) {
        return _total > 0 ? MIN(1, (double)(_copied + _inFile) / _total) : -1;
    }
}

- (NSString *)detail
{
    @synchronized(self) {
        return _total > 0 ? [NSString stringWithFormat:@"%@ OF %@", shown_size(MIN(_total, _copied + _inFile)), shown_size(_total)].uppercaseString : @"";
    }
}

- (void)tell:(BOOL)now
{
    NSTimeInterval t = NSProcessInfo.processInfo.systemUptime;
    if (!now && t - _told < 0.1)
        return;
    _told = t;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!self->_over && self.progress)
            self.progress();
    });
}

- (void)start
{
    dispatch_async(work_queue(), ^{
        @autoreleasepool {
            for (Change *c in self->_moves) {
                if (self.stopped)
                    break;
                [self doOne:c];
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_over = YES;
            if (self.finished)
                self.finished();
            self.finished = nil;
            self.progress = nil;
            self.ask = nil;
        });
    });
}

- (void)fail:(int)code item:(NSURL *)item text:(NSString *)text { [_failed addObject:failure(code, item, text)]; }

- (WorkChoice)choiceFor:(NSURL *)item taken:(NSURL *)taken
{
    if (_always)
        return _choice;
    if (!self.ask)
        return WorkKeepBoth;
    dispatch_semaphore_t answered = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_main_queue(), ^{
        self.ask(item, taken, ^(WorkChoice choice, BOOL forAll) {
            self->_choice = choice;
            self->_always = forAll;
            dispatch_semaphore_signal(answered);
        });
    });
    dispatch_semaphore_wait(answered, DISPATCH_TIME_FOREVER);
    return _choice;
}

/* Into the Trash, remembering where it was. */
- (NSURL *)trash:(NSURL *)item
{
    NSURL *there = nil;
    NSError *e = nil;
    struct stat st;
    BOOL link = lstat(item.fileSystemRepresentation, &st) == 0 && S_ISLNK(st.st_mode);
    if (![NSFileManager.defaultManager trashItemAtURL:item resultingItemURL:&there error:&e] || !there) {
        [_failed addObject:e ?: failure(EIO, item, nil)];
        return nil;
    }
    const char *path = item.fileSystemRepresentation;
    if (!same_file(there.URLByDeletingLastPathComponent, trash_folder())) {
        char real[PATH_MAX];
        const char *root = volume_of(there).fileSystemRepresentation;
        NSURL *in = item.URLByDeletingLastPathComponent;
        if (root && realpath(in.fileSystemRepresentation, real) && !strncmp(real, root, strlen(root)) && (!real[strlen(root)] || real[strlen(root)] == '/'))
            path = [[@(real + strlen(root)) stringByAppendingPathComponent:item.lastPathComponent] stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"/"]].fileSystemRepresentation;
    }
    if (!link) /* (if it won't be written on, it can't be put back, but is there) */
        setxattr(there.fileSystemRepresentation, PUT_BACK, path, strlen(path), 0, XATTR_NOFOLLOW);
    [_did addObject:[Change from:item to:there]];
    return there;
}

- (void)doOne:(Change *)c
{
    NSURL *from = c.from;
    if (c.is) {
        NSError *e = nil;
        NSArray *had = tags_of(from);
        if (!exists(from))
            [self fail:ENOENT item:from text:[NSString stringWithFormat:@"“%@” isn’t there any more.", shown_name(from)]];
        else if (!set_tags(from, c.is, &e))
            [_failed addObject:failure(EACCES, from, [NSString stringWithFormat:@"“%@” can’t be tagged. %@", shown_name(from), e.localizedFailureReason ?: @""])];
        else if (![had isEqualToArray:c.is])
            [_did addObject:[Change tagsOf:from from:had to:c.is]];
        return;
    }
    if (!exists(from)) {
        [self fail:ENOENT item:from text:[NSString stringWithFormat:@"“%@” isn’t there any more.", shown_name(from)]];
        return;
    }
    @synchronized(self) {
        _name = shown_name(from);
        _total = _copied = _inFile = 0;
    }
    if (_kind == WorkTrash || (!_folder && (!c.to || is_in_trash(c.to)))) {
        NSURL *there = [self trash:from];
        if (there)
            [_now addObject:there];
        return;
    }
    NSURL *folder = _folder ?: c.to.URLByDeletingLastPathComponent;
    NSURL *to = c.to ?: [folder URLByAppendingPathComponent:from.lastPathComponent];
    if (_kind == WorkMove && same_file(from, to)) {
        if (![from.lastPathComponent isEqualToString:to.lastPathComponent] && rename_only(from, to) == 0)
            [_did addObject:[Change from:from to:to]];
        [_now addObject:to];
        return;
    }
    if (is_within(folder, from)) {
        [self fail:EINVAL item:from text:[NSString stringWithFormat:@"“%@” can’t be put into itself.", shown_name(from)]];
        return;
    }
    NSURL *replaced = nil;
    if (exists(to)) {
        if (same_file(from, to)) {
            to = free_name(folder, from.lastPathComponent, YES);
        } else {
            switch ([self choiceFor:from taken:to]) {
            case WorkReplace:
                if (is_within(from.URLByDeletingLastPathComponent, to)) {
                    [self fail:EINVAL item:from
                          text:[NSString stringWithFormat:@"“%@” can’t replace the folder it is in.", shown_name(from)]];
                    return;
                }
                replaced = to;
                break;
            case WorkKeepBoth:
                to = free_name(folder, to.lastPathComponent, NO);
                break;
            case WorkSkip:
                return;
            case WorkStop:
                [self stop];
                return;
            }
        }
    }
    struct stat a, b;
    BOOL together = lstat(from.fileSystemRepresentation, &a) == 0 && stat(folder.fileSystemRepresentation, &b) == 0 && a.st_dev == b.st_dev;
    NSURL *whole = from;
    int noted = -1;
    if (_kind == WorkCopy || !together) {
        whole = [folder URLByAppendingPathComponent:[GROWING stringByAppendingString:NSUUID.UUID.UUIDString]];
        noted = note(whole);
        int e = [self copy:from to:whole];
        if (e) {
            [NSFileManager.defaultManager removeItemAtURL:whole error:NULL];
            note_over(noted, whole);
            if (!self.stopped)
                [self fail:e item:from text:nil];
            return;
        }
    }
    /* (the old one goes only now that the new one is whole) */
    if (replaced && ![self trash:replaced]) {
        if (whole != from)
            [NSFileManager.defaultManager removeItemAtURL:whole error:NULL];
        note_over(noted, whole);
        return;
    }
    int e = rename_only(whole, to);
    if (e == EEXIST) { /* someone was quicker */
        to = free_name(folder, to.lastPathComponent, NO);
        e = rename_only(whole, to);
    }
    if (e) {
        [self fail:e item:from text:nil];
        if (whole != from)
            [NSFileManager.defaultManager removeItemAtURL:whole error:NULL];
        note_over(noted, whole);
        return;
    }
    note_over(noted, whole);
    removexattr(to.fileSystemRepresentation, PUT_BACK, XATTR_NOFOLLOW);
    [_now addObject:to];
    if (_kind == WorkCopy) {
        [_did addObject:[Change from:nil to:to]];
    } else if (whole != from) {
        NSError *error = nil;
        if ([NSFileManager.defaultManager removeItemAtURL:from error:&error]) {
            [_did addObject:[Change from:from to:to]];
        } else { /* it's in both places: say so */
            [_did addObject:[Change from:nil to:to]];
            [_failed addObject:error];
        }
    } else {
        [_did addObject:[Change from:from to:to]];
    }
}

static int
copy_callback(int what, int stage, copyfile_state_t state, const char *from, const char *to, void *context)
{
    Work *w = (__bridge Work *)context;
    if (stage == COPYFILE_ERR || w.stopped)
        return COPYFILE_QUIT;
    if (what == COPYFILE_COPY_DATA && stage == COPYFILE_PROGRESS) {
        off_t n = 0;
        long long half;
        copyfile_state_get(state, COPYFILE_STATE_COPIED, &n);
        @synchronized(w) {
            w->_inFile = n;
            half = w->_total / 2;
        }
        /* (a test that watches a copy: half of it is made until the test takes this file away, or it's stopped) */
        const char *hold = getenv("FINCH_FILES_HOLD");
        if (hold && n >= half) {
            [w tell:YES];
            while (!w.stopped && !access(hold, F_OK))
                usleep(20000);
        }
    } else if (what == COPYFILE_RECURSE_FILE && stage == COPYFILE_FINISH) {
        struct stat st;
        @synchronized(w) {
            w->_inFile = 0;
            if (lstat(from, &st) == 0)
                w->_copied += st.st_size;
        }
    }
    [w tell:NO];
    return COPYFILE_CONTINUE;
}

/* All of an item, with what is known about it; as a clone where the volume can. 0, or an errno. */
- (int)copy:(NSURL *)from to:(NSURL *)to
{
    __block long long total = 0;
    count_in(from, ^BOOL(long long bytes, long files, BOOL done) {
        total = bytes;
        return !self.stopped;
    });
    if (self.stopped)
        return ECANCELED;
    @synchronized(self) {
        _total = total;
    }
    [self tell:YES];
    copyfile_state_t state = copyfile_state_alloc();
    copyfile_state_set(state, COPYFILE_STATE_STATUS_CB, copy_callback);
    copyfile_state_set(state, COPYFILE_STATE_STATUS_CTX, (__bridge void *)self);
    copyfile_flags_t flags = COPYFILE_ALL | COPYFILE_RECURSIVE | COPYFILE_NOFOLLOW_SRC | COPYFILE_EXCL;
    if (!getenv("FINCH_FILES_HOLD"))
        flags |= COPYFILE_CLONE;
    int e = copyfile(from.fileSystemRepresentation, to.fileSystemRepresentation, state, flags) ? errno ?: EIO : 0;
    copyfile_state_free(state);
    if (!e && self.stopped)
        e = ECANCELED;
    return e;
}

@end

#pragma mark - History

@interface Deed : NSObject
@property (copy) NSString *name;
@property (copy) NSArray<Change *> *changes;
@end
@implementation Deed
@end

@implementation History {
    NSMutableArray<Deed *> *_past, *_future;
    Deed *_turning;   /* being undone or redone */
    BOOL _back;
}

+ (History *)shared
{
    static History *h;
    if (!h) {
        h = [self new];
        h->_past = [NSMutableArray array];
        h->_future = [NSMutableArray array];
    }
    return h;
}

- (void)did:(NSString *)what changes:(NSArray<Change *> *)changes
{
    if (!changes.count)
        return;
    Deed *d = [Deed new];
    d.name = what;
    d.changes = changes;
    [_past addObject:d];
    if (_past.count > 100)
        [_past removeObjectAtIndex:0];
    [_future removeAllObjects];
}

- (NSString *)undoName { return _turning ? nil : _past.lastObject.name; }
- (NSString *)redoName { return _turning ? nil : _future.lastObject.name; }

- (Work *)turn:(BOOL)back
{
    NSMutableArray *from = back ? _past : _future;
    if (_turning || !from.count)
        return nil;
    _turning = from.lastObject;
    _back = back;
    [from removeLastObject];
    NSMutableArray *moves = [NSMutableArray array];
    for (Change *c in _turning.changes.reverseObjectEnumerator)
        [moves addObject:c.is ? [Change tagsOf:c.to from:c.is to:c.was] : [Change from:c.to to:c.from]]; /* (what was made goes to the Trash) */
    return [Work moves:moves];
}

- (Work *)undoWork { return [self turn:YES]; }
- (Work *)redoWork { return [self turn:NO]; }

/* What has been turned back can be turned again. */
- (void)settle:(Work *)work
{
    Deed *d = _turning;
    _turning = nil;
    if (!d || !work.done.count)
        return;
    d.changes = work.done;
    [_back ? _future : _past addObject:d];
}

@end
