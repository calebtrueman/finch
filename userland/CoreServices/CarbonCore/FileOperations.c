/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Copying, moving, trashing and replacing files and folders (Files.h: FSCopyObjectSync and its family, FSFileOperation,
 * FSReplaceObject).
 *
 * An object is first looked through, so that a copy knows how much there is to do and never copies what it made itself,
 * and is made under a name of its own beside where it's to go: what's overwritten stays until its successor is whole.
 *
 * Differences from macOS: progress counts what was really copied (macOS counts a byte more here and there), and tells of
 * every object once when it's looked at, and as it's begun and done.
 */
#include "CarbonCore_Finch.h"

#include <CoreFoundation/CFRuntime.h>
#include <copyfile.h>
#include <errno.h>
#include <fts.h>
#include <pthread.h>
#include <removefile.h>
#include <sys/acl.h>
#include <sys/attr.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <sys/xattr.h>
#include <unistd.h>

FINCH_HIDDEN OSErr _FinchErrnoToOSErr(int e);
FINCH_HIDDEN const char *_FinchHome(void);
FINCH_HIDDEN OSErr _FinchRefPath(const FSRef *ref, char *path, size_t size);

enum { kCopy, kMove, kTrash };

struct object {
    char *path; /* below the source; "" is itself */
    mode_t mode;
    off_t size;
    bool seen; /* counts for a person: not something inside a package */
};

struct __FSFileOperation {
    CFRuntimeBase base;
    pthread_mutex_t lock;
    int action;
    OptionBits options;
    char source[PATH_MAX], directory[PATH_MAX], target[PATH_MAX];
    bool started, cancelled;
    /* who's told, and where */
    FSFileOperationStatusProcPtr tellRef;
    FSPathFileOperationStatusProcPtr tellPath;
    FSFileOperationClientContext context;
    CFTimeInterval interval, last;
    CFMutableArrayRef places, notes; /* loops and modes by turns; what they're to be told */
    CFRunLoopSourceRef source_;
    /* as it stands */
    FSFileOperationStage stage;
    OSStatus error;
    char item[PATH_MAX];
    CFDictionaryRef status;
    UInt64 bytes, bytesDone, objects, objectsDone, seen, seenDone;
    CFAbsoluteTime begun;
};
typedef struct __FSFileOperation Operation;

#pragma mark - Doing it

static bool
is_package_name(const char *name)
{
    static const char *const endings[] = {".app", ".bundle", ".plugin", ".kext", ".rtfd", ".pkg", ".mpkg", ".prefPane", ".component", ".saver", ".wdgt", ".qlgenerator", ".mdimporter"};
    const char *dot = strrchr(name, '.');
    for (size_t i = 0; dot && i < sizeof endings / sizeof *endings; i++)
        if (!strcasecmp(dot, endings[i]))
            return true;
    return false;
}

static void tell(Operation *op, FSFileOperationStage stage, const char *item, OSStatus error);

static bool
cancelled(Operation *op)
{
    if (!op)
        return false;
    pthread_mutex_lock(&op->lock);
    bool is = op->cancelled;
    pthread_mutex_unlock(&op->lock);
    return is;
}

/* What there is to copy, folders before what's in them. */
static OSStatus
look_through(Operation *op, const char *source, OptionBits options, struct object **objects, size_t *count)
{
    char *paths[] = {(char *)source, NULL};
    FTS *fts = fts_open(paths, FTS_PHYSICAL | FTS_NOCHDIR, NULL);
    if (!fts)
        return _FinchErrnoToOSErr(errno);
    size_t room = 0, prefix = strlen(source);
    OSStatus error = noErr;
    int package = -1; /* the depth of the package that this is in */
    for (FTSENT *each; !error && (each = fts_read(fts));) {
        if (each->fts_info == FTS_DP)
            continue;
        if (each->fts_info == FTS_ERR || each->fts_info == FTS_NS || each->fts_info == FTS_DNR) {
            if (!(options & kFSFileOperationSkipSourcePermissionErrors) || (each->fts_errno != EACCES && each->fts_errno != EPERM))
                error = _FinchErrnoToOSErr(each->fts_errno);
            continue;
        }
        if (*count == room) {
            struct object *more = realloc(*objects, (room = room ? room * 2 : 16) * sizeof *more);
            if (!more) {
                error = memFullErr;
                break;
            }
            *objects = more;
        }
        if (package >= each->fts_level)
            package = -1;
        struct object found = {strdup(each->fts_path + prefix), each->fts_statp->st_mode, S_ISREG(each->fts_statp->st_mode) ? each->fts_statp->st_size : 0, package < 0};
        (*objects)[(*count)++] = found;
        if (package < 0 && S_ISDIR(found.mode) && is_package_name(each->fts_name))
            package = each->fts_level;
        if (op) {
            tell(op, kFSOperationStagePreflighting, each->fts_path, noErr);
            op->bytes += (UInt64)found.size, op->objects++, op->seen += found.seen;
            if (cancelled(op))
                error = userCanceledErr;
        }
    }
    fts_close(fts);
    return error;
}

static int
remove_all(const char *path)
{
    return removefile(path, NULL, REMOVEFILE_RECURSIVE);
}

static OSStatus
copy(Operation *op, const char *source, const char *target, const char *shown, OptionBits options)
{
    struct object *objects = NULL;
    size_t count = 0;
    OSStatus error = look_through(op, source, options, &objects, &count);
    for (size_t i = 0; i < count && !error; i++) {
        char from[PATH_MAX], to[PATH_MAX], telling[PATH_MAX];
        snprintf(from, sizeof from, "%s%s", source, objects[i].path);
        snprintf(to, sizeof to, "%s%s", target, objects[i].path);
        snprintf(telling, sizeof telling, "%s%s", shown, objects[i].path);
        if (op)
            tell(op, kFSOperationStageRunning, telling, noErr);
        int failed = S_ISDIR(objects[i].mode) ? mkdir(to, 0700) : copyfile(from, to, NULL, COPYFILE_CLONE);
        if (failed && !((options & kFSFileOperationSkipSourcePermissionErrors) && errno == EACCES))
            error = _FinchErrnoToOSErr(errno);
        if (op && !error) {
            op->bytesDone += (UInt64)objects[i].size, op->objectsDone++, op->seenDone += objects[i].seen;
            tell(op, kFSOperationStageRunning, telling, noErr);
        }
        if (cancelled(op))
            error = userCanceledErr;
    }
    /* folders get their dates and permissions once they are full */
    for (size_t i = count; i-- > 0 && !error;) {
        char from[PATH_MAX], to[PATH_MAX];
        if (!S_ISDIR(objects[i].mode))
            continue;
        snprintf(from, sizeof from, "%s%s", source, objects[i].path);
        snprintf(to, sizeof to, "%s%s", target, objects[i].path);
        if (copyfile(from, to, NULL, COPYFILE_METADATA | COPYFILE_NOFOLLOW))
            error = _FinchErrnoToOSErr(errno);
    }
    for (size_t i = 0; i < count; i++)
        free(objects[i].path);
    free(objects);
    if (error)
        remove_all(target);
    return error;
}

/* Put what's at a path in the place of another, whatever is there. */
static OSStatus
put_over(const char *from, const char *to)
{
    if (!rename(from, to))
        return noErr;
    if (errno != ENOTEMPTY && errno != EEXIST && errno != EISDIR && errno != ENOTDIR)
        return _FinchErrnoToOSErr(errno);
    char aside[PATH_MAX];
    snprintf(aside, sizeof aside, "%s.old-%d", to, getpid());
    if (rename(to, aside))
        return _FinchErrnoToOSErr(errno);
    if (rename(from, to)) {
        int why = errno;
        rename(aside, to);
        return _FinchErrnoToOSErr(why);
    }
    remove_all(aside);
    return noErr;
}

static OSStatus
transfer(Operation *op, int action, const char *source, const char *directory, const char *target, OptionBits options)
{
    struct stat from, to;
    if (lstat(source, &from))
        return _FinchErrnoToOSErr(errno);
    bool there = !lstat(target, &to), same = there && from.st_dev == to.st_dev && from.st_ino == to.st_ino;
    if (action != kCopy && op)
        tell(op, kFSOperationStagePreflighting, source, noErr);
    if (action != kCopy && same)
        return noErr;
    if (there && (same || !(options & kFSFileOperationOverwrite))) {
        if (op && action == kCopy) { /* it's looked through before that's found */
            struct object *objects = NULL;
            size_t count = 0;
            look_through(op, source, options, &objects, &count);
            while (count)
                free(objects[--count].path);
            free(objects);
        }
        return dupFNErr;
    }
    if (action != kCopy) {
        OSStatus error = put_over(source, target);
        if (error != diffVolErr || (options & kFSFileOperationDoNotMoveAcrossVolumes))
            return error;
    }
    char beside[PATH_MAX];
    snprintf(beside, sizeof beside, "%s/.finch-copy-%d-%x", directory, getpid(), arc4random());
    OSStatus error = copy(op, source, beside, target, options);
    if (!error && (error = put_over(beside, target)))
        remove_all(beside);
    if (!error && action != kCopy && remove_all(source))
        error = _FinchErrnoToOSErr(errno);
    return error;
}

/* Where an object goes: the folder's path, and in it the name asked for or the object's own. */
static OSStatus
find_target(int action, const char *source, const char *directory, CFStringRef name, char target[PATH_MAX])
{
    struct stat st;
    if (!source || !directory)
        return paramErr;
    if (lstat(source, &st) || stat(directory, &st))
        return _FinchErrnoToOSErr(errno);
    if (!S_ISDIR(st.st_mode))
        return errFSNotAFolder;
    char own[PATH_MAX], leaf[NAME_MAX * 3 + 1] = "";
    strlcpy(own, source, sizeof own);
    for (size_t n = strlen(own); n > 1 && own[n - 1] == '/';)
        own[--n] = 0;
    if (name) {
        CFMutableStringRef posix = CFStringCreateMutableCopy(NULL, 0, name); /* (a slash in a name is a colon in a path) */
        CFStringFindAndReplace(posix, CFSTR("/"), CFSTR(":"), CFRangeMake(0, CFStringGetLength(posix)), 0);
        bool fits = CFStringGetFileSystemRepresentation(posix, leaf, sizeof leaf);
        CFRelease(posix);
        if (!fits)
            return bdNamErr;
    } else {
        strlcpy(leaf, strrchr(own, '/') ? strrchr(own, '/') + 1 : own, sizeof leaf);
    }
    size_t length = strlen(directory);
    if (snprintf(target, PATH_MAX, "%s%s%s", directory, length && directory[length - 1] == '/' ? "" : "/", leaf) >= PATH_MAX)
        return bdNamErr;
    return noErr;
}

/* The Trash of the volume an object is on, and a name that's free in it ("name 2.txt"), as NSFileManager's. */
static OSStatus
find_trash(const char *source, char directory[PATH_MAX], char target[PATH_MAX])
{
    struct stat st, home;
    if (!source)
        return paramErr;
    if (lstat(source, &st))
        return _FinchErrnoToOSErr(errno);
    strlcpy(directory, _FinchHome(), PATH_MAX);
    struct statfs volume;
    if (!stat(directory, &home) && home.st_dev != st.st_dev && !statfs(source, &volume) && strcmp(volume.f_mntonname, "/")) {
        snprintf(directory, PATH_MAX, "%s/.Trashes", volume.f_mntonname);
        mkdir(directory, 01333);
        snprintf(directory + strlen(directory), PATH_MAX - strlen(directory), "/%u", getuid());
    } else {
        strlcat(directory, "/.Trash", PATH_MAX);
    }
    if (mkdir(directory, 0700) && errno != EEXIST)
        return _FinchErrnoToOSErr(errno);
    OSStatus error = find_target(kTrash, source, directory, NULL, target);
    char plain[PATH_MAX];
    strlcpy(plain, target, sizeof plain);
    char *leaf = strrchr(plain, '/') + 1, *dot = strrchr(leaf, '.');
    size_t base = dot && dot != leaf ? (size_t)(dot - plain) : strlen(plain);
    for (int i = 2; !error && !lstat(target, &st); i++)
        snprintf(target, PATH_MAX, "%.*s %d%s", (int)base, plain, i, plain + base);
    return error;
}

static OSStatus
now(int action, const char *source, const char *directory, CFStringRef name, char **target, OptionBits options)
{
    char where[PATH_MAX], trash[PATH_MAX];
    if (target)
        *target = NULL;
    OSStatus error = action == kTrash ? find_trash(source, trash, where) : find_target(action, source, directory, name, where);
    if (!error)
        error = transfer(NULL, action, source, action == kTrash ? trash : directory, where, action == kTrash ? 0 : options);
    if (!error && target)
        *target = strdup(where);
    return error;
}

static OSStatus
now_by_ref(int action, const FSRef *source, const FSRef *directory, CFStringRef name, FSRef *target, OptionBits options)
{
    char from[PATH_MAX], to[PATH_MAX], *made = NULL;
    if (!source || (action != kTrash && !directory))
        return paramErr;
    OSStatus error = _FinchRefPath(source, from, sizeof from);
    if (!error && action != kTrash)
        error = _FinchRefPath(directory, to, sizeof to);
    if (!error)
        error = now(action, from, to, name, &made, options);
    if (!error && target)
        error = FSPathMakeRefWithOptions((const UInt8 *)made, kFSPathMakeRefDoNotFollowLeafSymlink, target, NULL);
    free(made);
    return error;
}

OSStatus FSPathCopyObjectSync(const char *source, const char *directory, CFStringRef name, char **target, OptionBits options) { return now(kCopy, source, directory, name, target, options); }
OSStatus FSPathMoveObjectSync(const char *source, const char *directory, CFStringRef name, char **target, OptionBits options) { return now(kMove, source, directory, name, target, options); }
OSStatus FSPathMoveObjectToTrashSync(const char *source, char **target, OptionBits options) { return now(kTrash, source, NULL, NULL, target, options); }
OSStatus FSCopyObjectSync(const FSRef *source, const FSRef *directory, CFStringRef name, FSRef *target, OptionBits options) { return now_by_ref(kCopy, source, directory, name, target, options); }
OSStatus FSMoveObjectSync(const FSRef *source, const FSRef *directory, CFStringRef name, FSRef *target, OptionBits options) { return now_by_ref(kMove, source, directory, name, target, options); }
OSStatus FSMoveObjectToTrashSync(const FSRef *source, FSRef *target, OptionBits options) { return now_by_ref(kTrash, source, NULL, NULL, target, options); }

#pragma mark - Operations

static CFTypeID operation_type;

static void
operation_finalize(CFTypeRef value)
{
    Operation *op = (Operation *)value;
    if (op->context.release && op->context.info)
        op->context.release(op->context.info);
    if (op->source_) {
        CFRunLoopSourceInvalidate(op->source_);
        CFRelease(op->source_);
    }
    CFRelease(op->places);
    CFRelease(op->notes);
    if (op->status)
        CFRelease(op->status);
    pthread_mutex_destroy(&op->lock);
}

static const CFRuntimeClass operation_class = {.className = "FSFileOperation", .finalize = operation_finalize};

CFTypeID
FSFileOperationGetTypeID(void)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        operation_type = _CFRuntimeRegisterClass(&operation_class);
    });
    return operation_type;
}

/* Tell the client what the source was signalled for. */
static void
perform(void *info)
{
    Operation *op = info;
    CFRetain(op);
    for (;;) {
        pthread_mutex_lock(&op->lock);
        CFArrayRef note = CFArrayGetCount(op->notes) ? CFRetain(CFArrayGetValueAtIndex(op->notes, 0)) : NULL;
        if (note)
            CFArrayRemoveValueAtIndex(op->notes, 0);
        pthread_mutex_unlock(&op->lock);
        if (!note)
            break;
        SInt32 stage, error;
        char item[PATH_MAX];
        CFNumberGetValue(CFArrayGetValueAtIndex(note, 0), kCFNumberSInt32Type, &stage);
        CFNumberGetValue(CFArrayGetValueAtIndex(note, 1), kCFNumberSInt32Type, &error);
        CFStringGetFileSystemRepresentation(CFArrayGetValueAtIndex(note, 2), item, sizeof item);
        CFDictionaryRef status = CFArrayGetValueAtIndex(note, 3);
        if (op->tellPath) {
            op->tellPath(op, item, (FSFileOperationStage)stage, error, status, op->context.info);
        } else if (op->tellRef) {
            FSRef ref;
            bool made = !FSPathMakeRefWithOptions((const UInt8 *)item, kFSPathMakeRefDoNotFollowLeafSymlink, &ref, NULL);
            op->tellRef(op, made ? &ref : NULL, (FSFileOperationStage)stage, error, status, op->context.info);
        }
        CFRelease(note);
    }
    CFRelease(op);
}

static void
put_number(CFMutableDictionaryRef to, CFStringRef key, SInt64 value)
{
    CFNumberRef number = CFNumberCreate(NULL, kCFNumberSInt64Type, &value);
    CFDictionarySetValue(to, key, number);
    CFRelease(number);
}

static void
tell(Operation *op, FSFileOperationStage stage, const char *item, OSStatus error)
{
    CFMutableDictionaryRef status = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    /* while it's looked through, what's done is what has been looked at */
    bool looking = stage == kFSOperationStagePreflighting || (stage == kFSOperationStageComplete && !op->objectsDone);
    put_number(status, kFSOperationBytesCompleteKey, (SInt64)(looking ? op->bytes : op->bytesDone));
    put_number(status, kFSOperationObjectsCompleteKey, (SInt64)(looking ? op->objects : op->objectsDone));
    put_number(status, kFSOperationUserVisibleObjectsCompleteKey, (SInt64)(looking ? op->seen : op->seenDone));
    if (stage != kFSOperationStagePreflighting && op->objects && !(op->options & kFSFileOperationSkipPreflight)) {
        put_number(status, kFSOperationTotalBytesKey, (SInt64)op->bytes);
        put_number(status, kFSOperationTotalObjectsKey, (SInt64)op->objects);
        put_number(status, kFSOperationTotalUserVisibleObjectsKey, (SInt64)op->seen);
        put_number(status, kFSOperationBytesRemainingKey, (SInt64)(looking ? 0 : op->bytes - op->bytesDone));
        put_number(status, kFSOperationObjectsRemainingKey, (SInt64)(looking ? 0 : op->objects - op->objectsDone));
        put_number(status, kFSOperationUserVisibleObjectsRemainingKey, (SInt64)(looking ? 0 : op->seen - op->seenDone));
        if (!looking) {
            CFAbsoluteTime taken = CFAbsoluteTimeGetCurrent() - op->begun;
            put_number(status, kFSOperationThroughputKey, taken > 0.001 ? (SInt64)(op->bytesDone / taken) : 0);
        }
    }
    pthread_mutex_lock(&op->lock);
    CFAbsoluteTime time = CFAbsoluteTimeGetCurrent();
    bool due = stage != op->stage || time - op->last >= op->interval;
    op->stage = stage;
    op->error = error;
    strlcpy(op->item, item, sizeof op->item);
    if (op->status)
        CFRelease(op->status);
    op->status = status;
    if (due && (op->tellPath || op->tellRef) && op->source_) {
        op->last = time;
        SInt32 values[] = {(SInt32)stage, error};
        CFTypeRef note[] = {CFNumberCreate(NULL, kCFNumberSInt32Type, &values[0]), CFNumberCreate(NULL, kCFNumberSInt32Type, &values[1]),
                            CFStringCreateWithFileSystemRepresentation(NULL, item) ?: CFRetain(CFSTR("")), status};
        CFArrayRef all = CFArrayCreate(NULL, note, 4, &kCFTypeArrayCallBacks);
        CFArrayAppendValue(op->notes, all);
        CFRelease(all);
        for (int i = 0; i < 3; i++)
            CFRelease(note[i]);
        CFRunLoopSourceSignal(op->source_);
        for (CFIndex i = 0; i < CFArrayGetCount(op->places); i += 2)
            CFRunLoopWakeUp((CFRunLoopRef)CFArrayGetValueAtIndex(op->places, i));
    }
    pthread_mutex_unlock(&op->lock);
}

FSFileOperationRef
FSFileOperationCreate(CFAllocatorRef allocator)
{
    Operation *op = (Operation *)_CFRuntimeCreateInstance(allocator, FSFileOperationGetTypeID(), sizeof(Operation) - sizeof(CFRuntimeBase), NULL);
    if (!op)
        return NULL;
    memset((char *)op + sizeof(CFRuntimeBase), 0, sizeof(Operation) - sizeof(CFRuntimeBase));
    pthread_mutex_init(&op->lock, NULL);
    op->places = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
    op->notes = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
    CFRunLoopSourceContext context = {.info = op, .perform = perform};
    op->source_ = CFRunLoopSourceCreate(NULL, 0, &context);
    return op;
}

OSStatus
FSFileOperationScheduleWithRunLoop(FSFileOperationRef op, CFRunLoopRef loop, CFStringRef mode)
{
    if (!op || !loop || !mode)
        return paramErr;
    pthread_mutex_lock(&op->lock);
    CFArrayAppendValue(op->places, loop);
    CFArrayAppendValue(op->places, mode);
    CFRunLoopAddSource(loop, op->source_, mode);
    pthread_mutex_unlock(&op->lock);
    return noErr;
}

OSStatus
FSFileOperationUnscheduleFromRunLoop(FSFileOperationRef op, CFRunLoopRef loop, CFStringRef mode)
{
    if (!op || !loop || !mode)
        return paramErr;
    pthread_mutex_lock(&op->lock);
    for (CFIndex i = 0; i < CFArrayGetCount(op->places); i += 2)
        if (CFEqual(CFArrayGetValueAtIndex(op->places, i), loop) && CFEqual(CFArrayGetValueAtIndex(op->places, i + 1), mode)) {
            CFArrayRemoveValueAtIndex(op->places, i);
            CFArrayRemoveValueAtIndex(op->places, i);
            CFRunLoopRemoveSource(loop, op->source_, mode);
            break;
        }
    pthread_mutex_unlock(&op->lock);
    return noErr;
}

OSStatus
FSFileOperationCancel(FSFileOperationRef op)
{
    if (!op)
        return paramErr;
    pthread_mutex_lock(&op->lock);
    op->cancelled = true;
    pthread_mutex_unlock(&op->lock);
    return noErr;
}

static void *
run(void *info)
{
    Operation *op = info;
    OSStatus error = cancelled(op) ? userCanceledErr : transfer(op, op->action, op->source, op->directory, op->target, op->options);
    tell(op, kFSOperationStageComplete, error ? op->directory : op->target, error);
    CFRelease(op);
    return NULL;
}

static OSStatus
start(Operation *op, int action, const char *source, const char *directory, CFStringRef name, OptionBits options, FSFileOperationStatusProcPtr byRef,
      FSPathFileOperationStatusProcPtr byPath, CFTimeInterval interval, const FSFileOperationClientContext *context)
{
    char target[PATH_MAX], trash[PATH_MAX];
    if (!op)
        return paramErr;
    OSStatus error = action == kTrash ? find_trash(source, trash, target) : find_target(action, source, directory, name, target);
    if (error)
        return error;
    pthread_mutex_lock(&op->lock);
    bool again = op->started;
    op->started = true;
    pthread_mutex_unlock(&op->lock);
    if (again)
        return paramErr;
    op->action = action;
    op->options = action == kTrash ? 0 : options;
    strlcpy(op->source, source, sizeof op->source);
    strlcpy(op->directory, action == kTrash ? trash : directory, sizeof op->directory);
    strlcpy(op->target, target, sizeof op->target);
    op->tellRef = byRef;
    op->tellPath = byPath;
    op->interval = interval;
    if (context) {
        op->context = *context;
        if (context->retain && context->info)
            op->context.info = (void *)context->retain(context->info);
    }
    op->begun = CFAbsoluteTimeGetCurrent();
    CFRetain(op);
    pthread_t thread;
    int failed = pthread_create(&thread, NULL, run, op);
    if (failed) {
        CFRelease(op);
        return _FinchErrnoToOSErr(failed);
    }
    pthread_detach(thread);
    return noErr;
}

static OSStatus
start_by_ref(Operation *op, int action, const FSRef *source, const FSRef *directory, CFStringRef name, OptionBits options, FSFileOperationStatusProcPtr callback,
             CFTimeInterval interval, const FSFileOperationClientContext *context)
{
    char from[PATH_MAX], to[PATH_MAX];
    if (!op || !source || (action != kTrash && !directory))
        return paramErr;
    OSStatus error = _FinchRefPath(source, from, sizeof from);
    if (!error && action != kTrash)
        error = _FinchRefPath(directory, to, sizeof to);
    return error ?: start(op, action, from, to, name, options, callback, NULL, interval, context);
}

OSStatus
FSCopyObjectAsync(FSFileOperationRef op, const FSRef *source, const FSRef *directory, CFStringRef name, OptionBits options, FSFileOperationStatusProcPtr callback,
                  CFTimeInterval interval, FSFileOperationClientContext *context)
{
    return start_by_ref(op, kCopy, source, directory, name, options, callback, interval, context);
}

OSStatus
FSMoveObjectAsync(FSFileOperationRef op, const FSRef *source, const FSRef *directory, CFStringRef name, OptionBits options, FSFileOperationStatusProcPtr callback,
                  CFTimeInterval interval, FSFileOperationClientContext *context)
{
    return start_by_ref(op, kMove, source, directory, name, options, callback, interval, context);
}

OSStatus
FSMoveObjectToTrashAsync(FSFileOperationRef op, const FSRef *source, OptionBits options, FSFileOperationStatusProcPtr callback, CFTimeInterval interval,
                         FSFileOperationClientContext *context)
{
    return start_by_ref(op, kTrash, source, NULL, NULL, options, callback, interval, context);
}

OSStatus
FSPathCopyObjectAsync(FSFileOperationRef op, const char *source, const char *directory, CFStringRef name, OptionBits options, FSPathFileOperationStatusProcPtr callback,
                      CFTimeInterval interval, FSFileOperationClientContext *context)
{
    return start(op, kCopy, source, directory, name, options, NULL, callback, interval, context);
}

OSStatus
FSPathMoveObjectAsync(FSFileOperationRef op, const char *source, const char *directory, CFStringRef name, OptionBits options, FSPathFileOperationStatusProcPtr callback,
                      CFTimeInterval interval, FSFileOperationClientContext *context)
{
    return start(op, kMove, source, directory, name, options, NULL, callback, interval, context);
}

OSStatus
FSPathMoveObjectToTrashAsync(FSFileOperationRef op, const char *source, OptionBits options, FSPathFileOperationStatusProcPtr callback, CFTimeInterval interval,
                             FSFileOperationClientContext *context)
{
    return start(op, kTrash, source, NULL, NULL, options, NULL, callback, interval, context);
}

OSStatus
FSPathFileOperationCopyStatus(FSFileOperationRef op, char **item, FSFileOperationStage *stage, OSStatus *error, CFDictionaryRef *status, void **info)
{
    if (!op)
        return paramErr;
    pthread_mutex_lock(&op->lock);
    if (item)
        *item = strdup(op->item);
    if (stage)
        *stage = op->stage;
    if (error)
        *error = op->error;
    if (status)
        *status = op->status ? CFRetain(op->status) : NULL;
    if (info)
        *info = op->context.info;
    pthread_mutex_unlock(&op->lock);
    return noErr;
}

OSStatus
FSFileOperationCopyStatus(FSFileOperationRef op, FSRef *item, FSFileOperationStage *stage, OSStatus *error, CFDictionaryRef *status, void **info)
{
    char *path = NULL;
    OSStatus failed = FSPathFileOperationCopyStatus(op, &path, stage, error, status, info);
    if (item) {
        memset(item, 0, sizeof *item);
        if (path && *path)
            FSPathMakeRefWithOptions((const UInt8 *)path, kFSPathMakeRefDoNotFollowLeafSymlink, item, NULL);
    }
    free(path);
    return failed;
}

#pragma mark - Replacing

static bool
parent_of(const char *path, char parent[PATH_MAX])
{
    strlcpy(parent, path, PATH_MAX);
    size_t n = strlen(parent);
    while (n > 1 && parent[n - 1] == '/')
        parent[--n] = 0;
    char *slash = strrchr(parent, '/');
    if (!slash) {
        strlcpy(parent, ".", PATH_MAX);
        return true;
    }
    slash[slash == parent] = 0;
    return true;
}

OSStatus
FSPathGetTemporaryDirectoryForReplaceObject(const char *original, char *directory, UInt32 size, OptionBits flags)
{
    struct stat st, there;
    char found[PATH_MAX], real[PATH_MAX];
    if (!original || !directory)
        return paramErr;
    if (lstat(original, &st))
        return _FinchErrnoToOSErr(errno);
    confstr(_CS_DARWIN_USER_TEMP_DIR, found, sizeof found);
    strlcat(found, "TemporaryItems", sizeof found);
    mkdir(found, 0700);
    if (stat(found, &there) || there.st_dev != st.st_dev)
        parent_of(original, found);
    if (!realpath(found, real) || strlcpy(directory, real, size) >= size)
        return fnfErr;
    return noErr;
}

OSStatus
FSGetTemporaryDirectoryForReplaceObject(const FSRef *original, FSRef *directory, OptionBits flags)
{
    char path[PATH_MAX], found[PATH_MAX];
    if (!original || !directory)
        return paramErr;
    OSStatus error = _FinchRefPath(original, path, sizeof path);
    if (!error)
        error = FSPathGetTemporaryDirectoryForReplaceObject(path, found, sizeof found, flags);
    return error ?: FSPathMakeRef((const UInt8 *)found, directory, NULL);
}

/* The Finder's information of the result: an old file's type and creator and whether its extension is hidden, and the
   label and custom icon of the new object if it has them. */
static void
merge_finder_info(const char *original, const char *replacement, bool files)
{
    UInt8 old[32] = {0}, new[32] = {0};
    if (getxattr(original, XATTR_FINDERINFO_NAME, old, sizeof old, 0, XATTR_NOFOLLOW) != sizeof old)
        return;
    bool had = getxattr(replacement, XATTR_FINDERINFO_NAME, new, sizeof new, 0, XATTR_NOFOLLOW) == sizeof new;
    if (!had) {
        memcpy(new, old, sizeof new);
    } else {
        if (files)
            memcpy(new, old, 8);
        UInt16 was = (UInt16)(old[8] << 8 | old[9]), is = (UInt16)(new[8] << 8 | new[9]);
        if (!(is & kColor))
            is |= was & kColor;
        is |= was & (kHasCustomIcon | kHasBundle);
        new[8] = (UInt8)(is >> 8), new[9] = (UInt8)is;
    }
    setxattr(replacement, XATTR_FINDERINFO_NAME, new, sizeof new, 0, XATTR_NOFOLLOW);
}

/* Give the replacement what the result keeps of the original. */
static void
merge_metadata(const char *original, const char *replacement, const struct stat *was, const struct stat *is, OptionBits flags)
{
    struct attrlist asked = {.bitmapcount = ATTR_BIT_MAP_COUNT, .commonattr = ATTR_CMN_CRTIME};
    struct timespec created = was->st_birthtimespec;
    bool files = S_ISREG(was->st_mode) && S_ISREG(is->st_mode), alike = (was->st_mode & S_IFMT) == (is->st_mode & S_IFMT);
    if (!(flags & kFSReplaceObjectReplaceMetadata)) {
        ssize_t size = listxattr(original, NULL, 0, XATTR_NOFOLLOW);
        char *names = size > 0 ? malloc((size_t)size) : NULL;
        size = names ? listxattr(original, names, (size_t)size, XATTR_NOFOLLOW) : 0;
        for (char *name = names; name && name < names + size; name += strlen(name) + 1) {
            if (!strcmp(name, XATTR_FINDERINFO_NAME) || !strcmp(name, XATTR_RESOURCEFORK_NAME) || getxattr(replacement, name, NULL, 0, 0, XATTR_NOFOLLOW) >= 0)
                continue;
            ssize_t length = getxattr(original, name, NULL, 0, 0, XATTR_NOFOLLOW);
            void *value = length >= 0 ? malloc((size_t)length + 1) : NULL;
            if (value && getxattr(original, name, value, (size_t)length, 0, XATTR_NOFOLLOW) == length)
                setxattr(replacement, name, value, (size_t)length, 0, XATTR_NOFOLLOW);
            free(value);
        }
        free(names);
        merge_finder_info(original, replacement, files);
    }
    if (!(flags & kFSReplaceObjectReplacePermissionInfo)) {
        mode_t mode = was->st_mode & 07777;
        if (!alike && !(flags & kFSReplaceObjectPreservePermissionInfo)) {
            mode_t read = mode & 0444, write = mode & 0222;
            mode = S_ISDIR(is->st_mode) ? read | read >> 2 | write | write >> 1 : read | write;
        }
        if (alike) {
            acl_t acl = acl_get_link_np(original, ACL_TYPE_EXTENDED);
            acl_t none = acl ? NULL : acl_init(0);
            if (acl || acl_get_link_np(replacement, ACL_TYPE_EXTENDED))
                acl_set_link_np(replacement, ACL_TYPE_EXTENDED, acl ?: none);
            acl_free(acl ?: none);
        }
        lchmod(replacement, mode);
    }
    setattrlist(replacement, &asked, &created, sizeof created, FSOPT_NOFOLLOW);
}

/* Whether the replacement can take the original's place, how, and what the paths are. */
static OSStatus
replace(const char *original, const char *replacement, CFStringRef newName, CFStringRef temporaryName, const char *temporaryDirectory, OptionBits flags, char result[PATH_MAX])
{
    enum { kBoth = kFSReplaceObjectPreservePermissionInfo | kFSReplaceObjectReplacePermissionInfo };
    struct stat was, is, st;
    if (!original || !replacement || (flags & kBoth) == kBoth)
        return paramErr;
    if (lstat(original, &was) || lstat(replacement, &is))
        return _FinchErrnoToOSErr(errno);
    if (was.st_dev != is.st_dev)
        return diffVolErr;
    bool backup = flags & kFSReplaceObjectSaveOriginalAsABackup, aside = backup || S_ISDIR(was.st_mode) || S_ISDIR(is.st_mode);
    if (aside && !temporaryName && !(backup && newName))
        return paramErr;
    if (!(flags & kFSReplaceObjectDoNotCheckObjectWriteAccess) && access(original, W_OK))
        return _FinchErrnoToOSErr(errno);
    char parent[PATH_MAX], temporary[PATH_MAX], directory[PATH_MAX];
    parent_of(original, parent);
    OSStatus error = find_target(kMove, original, parent, newName, result);
    if (error)
        return error;
    bool taken = !lstat(result, &st) && !(st.st_ino == was.st_ino) && !(st.st_ino == is.st_ino);
    if (taken && S_ISDIR(st.st_mode))
        return ioErr;
    if (aside) {
        if (temporaryDirectory)
            strlcpy(directory, temporaryDirectory, sizeof directory);
        else if ((error = FSPathGetTemporaryDirectoryForReplaceObject(original, directory, sizeof directory, 0)))
            return error;
        if ((error = find_target(kMove, original, directory, temporaryName, temporary)))
            return error;
        if (!lstat(temporary, &st))
            return dupFNErr;
    }
    merge_metadata(original, replacement, &was, &is, flags);
    if (aside && rename(original, temporary))
        return _FinchErrnoToOSErr(errno);
    if (rename(replacement, result)) {
        error = _FinchErrnoToOSErr(errno);
        if (aside)
            rename(temporary, original);
        return error;
    }
    if (aside && !backup)
        remove_all(temporary);
    else if (!aside && !lstat(original, &st) && st.st_ino == was.st_ino) /* the result has another name */
        unlink(original);
    return noErr;
}

OSStatus
FSPathReplaceObject(const char *original, const char *replacement, CFStringRef newName, CFStringRef temporaryName, const char *temporaryDirectory, OptionBits flags)
{
    char result[PATH_MAX];
    return replace(original, replacement, newName, temporaryName, temporaryDirectory, flags, result);
}

OSStatus
FSReplaceObject(const FSRef *original, const FSRef *replacement, CFStringRef newName, CFStringRef temporaryName, const FSRef *temporaryDirectory, OptionBits flags,
                FSRef *result)
{
    char from[PATH_MAX], with[PATH_MAX], directory[PATH_MAX], made[PATH_MAX];
    if (!original || !replacement)
        return paramErr;
    OSStatus error = _FinchRefPath(original, from, sizeof from);
    if (!error)
        error = _FinchRefPath(replacement, with, sizeof with);
    if (!error && temporaryDirectory)
        error = _FinchRefPath(temporaryDirectory, directory, sizeof directory);
    if (!error)
        error = replace(from, with, newName, temporaryName, temporaryDirectory ? directory : NULL, flags, made);
    if (!error && result)
        error = FSPathMakeRefWithOptions((const UInt8 *)made, kFSPathMakeRefDoNotFollowLeafSymlink, result, NULL);
    return error;
}
