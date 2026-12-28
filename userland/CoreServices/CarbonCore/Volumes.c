/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Volumes (Files.h): what they are, and mounting, unmounting and ejecting them, over the kernel's mounts and
 * DiskArbitration. Servers aren't mounted here (NetFS is where macOS does that, and Finch has none), so there is no
 * mount information to be had of a volume either.
 */
#include "CarbonCore_Finch.h"

#include <DiskArbitration/DiskArbitration.h>
#include <dlfcn.h>
#include <pthread.h>
#include <stdatomic.h>
#include <sys/attr.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <unistd.h>

FINCH_HIDDEN OSErr _FinchVolumeMount(FSVolumeRefNum volume, struct statfs *mount);
FINCH_HIDDEN FSVolumeRefNum _FinchVolumeRefNum(const struct statfs *mount);
FINCH_HIDDEN OSErr _FinchErrnoToOSErr(int e);

extern pid_t DADissenterGetProcessID(DADissenterRef dissenter); /* (exported, but in no public header) */

/* DiskArbitration, found when first needed (it links CoreServices, as on macOS). */
static void *
arbitration(const char *symbol)
{
    static void *library;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        library = dlopen("/System/Library/Frameworks/DiskArbitration.framework/Versions/A/DiskArbitration", RTLD_LAZY);
    });
    return library ? dlsym(library, symbol) : NULL;
}

#define DA(name) ((__typeof__(&name))arbitration(#name))

/* "disk3s1" of a mount from "/dev/disk3s1". */
static const char *
device_name(const struct statfs *mount)
{
    return strncmp(mount->f_mntfromname, "/dev/", 5) ? NULL : mount->f_mntfromname + 5;
}

OSStatus
FSCopyDiskIDForVolume(FSVolumeRefNum volume, CFStringRef *disk)
{
    struct statfs mount;
    if (!disk)
        return paramErr;
    OSErr error = _FinchVolumeMount(volume, &mount);
    if (error)
        return error;
    const char *name = device_name(&mount);
    if (!name)
        return nsvErr;
    *disk = CFStringCreateWithCString(NULL, name, kCFStringEncodingUTF8);
    return noErr;
}

static OSStatus
volume_of(const char *disk, FSVolumeRefNum *volume)
{
    struct statfs *mounts;
    int count = getmntinfo_r_np(&mounts, MNT_NOWAIT);
    OSStatus error = nsvErr;
    for (int i = 0; i < count && error; i++) {
        const char *name = device_name(&mounts[i]);
        if (name && !strcmp(name, disk))
            *volume = _FinchVolumeRefNum(&mounts[i]), error = noErr;
    }
    if (count > 0)
        free(mounts);
    return error;
}

OSStatus
FSGetVolumeForDiskID(CFStringRef disk, FSVolumeRefNum *volume)
{
    char name[128];
    if (!disk || !volume)
        return paramErr;
    return CFStringGetCString(disk, name, sizeof name, kCFStringEncodingUTF8) ? volume_of(name, volume) : nsvErr;
}

OSStatus
FSCopyDADiskForVolume(FSVolumeRefNum volume, DADiskRef *disk)
{
    CFStringRef name = NULL;
    if (!disk)
        return paramErr;
    *disk = NULL;
    OSStatus error = FSCopyDiskIDForVolume(volume, &name);
    if (error)
        return error;
    char plain[128];
    CFStringGetCString(name, plain, sizeof plain, kCFStringEncodingUTF8);
    CFRelease(name);
    DASessionRef session = DA(DASessionCreate) ? DA(DASessionCreate)(NULL) : NULL;
    if (session) {
        *disk = DA(DADiskCreateFromBSDName)(NULL, session, plain);
        CFRelease(session);
    }
    return *disk ? noErr : nsvErr;
}

OSStatus
FSGetVolumeForDADisk(DADiskRef disk, FSVolumeRefNum *volume)
{
    if (!disk || !volume)
        return paramErr;
    const char *name = DA(DADiskGetBSDName) ? DA(DADiskGetBSDName)(disk) : NULL;
    return name ? volume_of(name, volume) : nsvErr;
}

/* What a volume can do, from its own capabilities. */
OSStatus
FSGetVolumeParms(FSVolumeRefNum volume, GetVolParmsInfoBuffer *buffer, ByteCount size)
{
    struct statfs mount;
    if (!buffer)
        return paramErr;
    OSErr error = _FinchVolumeMount(volume, &mount);
    if (error)
        return error;
    struct attrlist asked = {.bitmapcount = ATTR_BIT_MAP_COUNT, .volattr = ATTR_VOL_INFO | ATTR_VOL_CAPABILITIES};
    struct {
        uint32_t length;
        vol_capabilities_attr_t can;
    } __attribute__((packed)) got = {0};
    getattrlist(mount.f_mntonname, &asked, &got, sizeof got, 0);
    uint32_t format = got.can.capabilities[VOL_CAPABILITIES_FORMAT] & got.can.valid[VOL_CAPABILITIES_FORMAT];
    uint32_t interfaces = got.can.capabilities[VOL_CAPABILITIES_INTERFACES] & got.can.valid[VOL_CAPABILITIES_INTERFACES];
    bool local = mount.f_flags & MNT_LOCAL;
    GetVolParmsInfoBuffer all = {.vMVersion = 5, .vMAttrib = 1 << bHasFolderLock | 1 << bSupportsAsyncRequests};
    all.vMExtendedAttributes = 1 << bSupportsHFSPlusAPIs | 1 << 4 | 1 << bSupportsLongNames | 1 << bParentModDateChanges;
    if (format & VOL_CAP_FMT_SYMBOLICLINKS)
        all.vMExtendedAttributes |= 1 << bSupportsSymbolicLinks;
    if (format & VOL_CAP_FMT_JOURNAL || !strcmp(mount.f_fstypename, "apfs"))
        all.vMExtendedAttributes |= 1 << bSupportsJournaling;
    if (format & VOL_CAP_FMT_CASE_SENSITIVE)
        all.vMExtendedAttributes |= 1 << bIsCaseSensitive;
    if (format & VOL_CAP_FMT_CASE_PRESERVING)
        all.vMExtendedAttributes |= 1 << bIsCasePreserving;
    if (interfaces & VOL_CAP_INT_EXTENDED_SECURITY)
        all.vMExtendedAttributes |= 1 << bSupportsExtendedFileSecurity;
    if (interfaces & VOL_CAP_INT_FLOCK || local)
        all.vMExtendedAttributes |= 1 << bSupportsExclusiveLocks;
    if (mount.f_flags & MNT_REMOVABLE)
        all.vMExtendedAttributes |= 1 << bIsRemovable | 1 << bIsEjectable | 1 << bIsOnExternalBus;
    else if (local)
        all.vMExtendedAttributes |= 1 << bIsOnInternalBus;
    if (mount.f_flags & MNT_AUTOMOUNTED)
        all.vMExtendedAttributes |= 1 << bIsAutoMounted;
    if (mount.f_flags & MNT_DONTBROWSE && strcmp(mount.f_mntonname, "/System/Volumes/Data")) /* (that one is shown as the startup disk) */
        all.vMExtendedAttributes |= 1 << bDoNotDisplay;
    long most = pathconf(mount.f_mntonname, _PC_NAME_MAX);
    all.vMMaxNameLength = (UniCharCount)(most > 0 ? most : NAME_MAX) / (local ? 3 : 1); /* (three bytes for a character of a name) */
    if (device_name(&mount)) { /* it's for the caller to keep, and nobody's to free: one for each device */
        static CFMutableDictionaryRef names;
        static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
        CFStringRef key = CFStringCreateWithCString(NULL, device_name(&mount), kCFStringEncodingUTF8);
        pthread_mutex_lock(&lock);
        if (!names)
            names = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, NULL);
        if (!CFDictionaryContainsKey(names, key))
            CFDictionarySetValue(names, key, strdup(device_name(&mount)));
        all.vMDeviceID = (void *)CFDictionaryGetValue(names, key);
        pthread_mutex_unlock(&lock);
        CFRelease(key);
    }
    memcpy(buffer, &all, size < sizeof all ? size : sizeof all);
    return noErr;
}

OSErr
FSSetVolumeInfo(FSVolumeRefNum volume, FSVolumeInfoBitmap which, const FSVolumeInfo *info)
{
    struct statfs mount;
    OSErr error = _FinchVolumeMount(volume, &mount);
    if (error || !which)
        return error;
    if (!info)
        return paramErr;
    if (which & ~(FSVolumeInfoBitmap)(kFSVolInfoCreateDate | kFSVolInfoModDate | kFSVolInfoBackupDate | kFSVolInfoFinderInfo))
        return paramErr; /* the rest isn't for anybody to set */
    /* a volume's dates and Finder information are its top folder's */
    FSRef top;
    FSCatalogInfo about = {.createDate = info->createDate, .contentModDate = info->modifyDate, .backupDate = info->backupDate};
    memcpy(about.finderInfo, info->finderInfo, sizeof about.finderInfo);
    memcpy(about.extFinderInfo, info->finderInfo + sizeof about.finderInfo, sizeof about.extFinderInfo);
    FSCatalogInfoBitmap fields = (which & kFSVolInfoCreateDate ? kFSCatInfoCreateDate : 0) | (which & kFSVolInfoModDate ? kFSCatInfoContentMod : 0) |
                                 (which & kFSVolInfoBackupDate ? kFSCatInfoBackupDate : 0) | (which & kFSVolInfoFinderInfo ? kFSCatInfoFinderInfo | kFSCatInfoFinderXInfo : 0);
    OSStatus status = FSPathMakeRef((const UInt8 *)mount.f_mntonname, &top, NULL);
    return status ? (OSErr)status : FSSetCatalogInfo(&top, fields, &about);
}

/* What's needed to mount a server again: Finch has no servers mounted this way. */
OSStatus
FSGetVolumeMountInfoSize(FSVolumeRefNum volume, ByteCount *size)
{
    struct statfs mount;
    OSErr error = _FinchVolumeMount(volume, &mount);
    return error ?: ioErr;
}

OSStatus
FSGetVolumeMountInfo(FSVolumeRefNum volume, BytePtr buffer, ByteCount size, ByteCount *actual)
{
    return FSGetVolumeMountInfoSize(volume, actual);
}

OSStatus FSVolumeMount(BytePtr buffer, FSVolumeRefNum *volume) { return paramErr; } /* (nothing is such information) */

/* APFS can't be searched this way, and says so on macOS too. */
OSErr
FSCatalogSearch(FSIterator iterator, const FSSearchParams *criteria, ItemCount most, ItemCount *count, Boolean *changed, FSCatalogInfoBitmap which, FSCatalogInfo *infos,
                FSRef *refs, FSSpecPtr specs, HFSUniStr255 *names)
{
    return iterator && criteria && count ? errFSOperationNotSupported : paramErr;
}

#pragma mark - Mounting

struct answer {
    dispatch_semaphore_t done;
    OSStatus status;
    pid_t dissenter;
};

static void
answered(DADiskRef disk, DADissenterRef dissenter, void *context)
{
    struct answer *wait = context;
    if (dissenter) {
        DAReturn why = DA(DADissenterGetStatus)(dissenter);
        wait->status = why == kDAReturnBusy ? fBsyErr : why == kDAReturnNotPermitted || why == kDAReturnNotPrivileged ? afpAccessDenied
            : why == kDAReturnNotFound || why == kDAReturnNotMounted ? nsvErr : ioErr;
        if (DA(DADissenterGetProcessID))
            wait->dissenter = DA(DADissenterGetProcessID)(dissenter);
    }
    dispatch_semaphore_signal(wait->done);
}

/* Have DiskArbitration do something with a disk and wait until it has. */
static OSStatus
arbitrate(const char *name, bool whole, pid_t *dissenter, void (^act)(DADiskRef disk, struct answer *wait))
{
    if (!DA(DASessionCreate))
        return ioErr;
    DASessionRef session = DA(DASessionCreate)(NULL);
    DADiskRef disk = session ? DA(DADiskCreateFromBSDName)(NULL, session, name) : NULL;
    CFDictionaryRef about = disk ? DA(DADiskCopyDescription)(disk) : NULL;
    struct answer wait = {.done = dispatch_semaphore_create(0)};
    if (!about) { /* no such disk */
        wait.status = nsvErr;
    } else {
        DADiskRef all = whole ? DA(DADiskCopyWholeDisk)(disk) : NULL;
        dispatch_queue_t queue = dispatch_queue_create("finch.files.volumes", NULL);
        DA(DASessionSetDispatchQueue)(session, queue);
        act(all ?: disk, &wait);
        dispatch_semaphore_wait(wait.done, DISPATCH_TIME_FOREVER);
        DA(DASessionSetDispatchQueue)(session, NULL);
        dispatch_release(queue);
        if (all)
            CFRelease(all);
        CFRelease(about);
    }
    dispatch_release(wait.done);
    if (disk)
        CFRelease(disk);
    if (session)
        CFRelease(session);
    if (dissenter)
        *dissenter = wait.dissenter;
    return wait.status;
}

OSStatus
FSMountLocalVolumeSync(CFStringRef disk, CFURLRef directory, FSVolumeRefNum *volume, OptionBits flags)
{
    char name[128];
    if (!disk)
        return paramErr;
    if (!CFStringGetCString(disk, name, sizeof name, kCFStringEncodingUTF8))
        return ioErr;
    OSStatus error = arbitrate(name, false, NULL, ^(DADiskRef what, struct answer *wait) {
        DA(DADiskMount)(what, directory, kDADiskMountOptionDefault, answered, wait);
    });
    if (error)
        return error == nsvErr ? ioErr : error; /* (no such disk) */
    FSVolumeRefNum found;
    error = volume_of(name, &found);
    if (!error && volume)
        *volume = found;
    return error;
}

OSStatus
FSEjectVolumeSync(FSVolumeRefNum volume, OptionBits flags, pid_t *dissenter)
{
    struct statfs mount;
    if (dissenter)
        *dissenter = 0;
    OSErr error = _FinchVolumeMount(volume, &mount);
    if (error)
        return error;
    const char *name = device_name(&mount);
    if (!name)
        return FSUnmountVolumeSync(volume, flags, dissenter);
    OSStatus status = arbitrate(name, true, dissenter, ^(DADiskRef what, struct answer *wait) {
        DA(DADiskUnmount)(what, kDADiskUnmountOptionWhole, answered, wait);
    });
    return status ?: arbitrate(name, true, dissenter, ^(DADiskRef what, struct answer *wait) {
        DA(DADiskEject)(what, kDADiskEjectOptionDefault, answered, wait);
    });
}

/* Finch has nothing to reach servers with. */
OSStatus
FSMountServerVolumeSync(CFURLRef url, CFURLRef directory, CFStringRef user, CFStringRef password, FSVolumeRefNum *volume, OptionBits flags)
{
    return url ? errFSOperationNotSupported : paramErr;
}

#pragma mark - Later

struct OpaqueFSVolumeOperation {
    _Atomic int references;
    pthread_mutex_t lock;
    int kind; /* kAsyncMountInProgress, kAsyncUnmountInProgress or kAsyncEjectInProgress; 0 until it's used */
    bool complete, cancelled;
    OSStatus status;
    FSVolumeRefNum volume;
    pid_t dissenter;
    void *data;
    void *callback;
    CFRunLoopRef loop;
    CFStringRef mode;
};

static void
let_go(FSVolumeOperation op)
{
    if (atomic_fetch_sub(&op->references, 1) != 1)
        return;
    if (op->loop)
        CFRelease(op->loop);
    if (op->mode)
        CFRelease(op->mode);
    pthread_mutex_destroy(&op->lock);
    free(op);
}

OSStatus
FSCreateVolumeOperation(FSVolumeOperation *made)
{
    if (!made)
        return paramErr;
    FSVolumeOperation op = calloc(1, sizeof *op);
    if (!op)
        return memFullErr;
    op->references = 1;
    pthread_mutex_init(&op->lock, NULL);
    *made = op;
    return noErr;
}

OSStatus
FSDisposeVolumeOperation(FSVolumeOperation op)
{
    if (!op)
        return paramErr;
    pthread_mutex_lock(&op->lock);
    bool busy = op->kind && !op->complete;
    pthread_mutex_unlock(&op->lock);
    if (busy)
        return fBsyErr;
    let_go(op);
    return noErr;
}

/* What was asked for is not called off, but nobody is told of it. */
OSStatus
FSCancelVolumeOperation(FSVolumeOperation op)
{
    if (!op || !op->kind)
        return paramErr;
    pthread_mutex_lock(&op->lock);
    op->cancelled = true;
    pthread_mutex_unlock(&op->lock);
    return noErr;
}

static OSStatus
begin(FSVolumeOperation op, int kind, void *data, void *callback, CFRunLoopRef loop, CFStringRef mode, OSStatus (^act)(FSVolumeRefNum *volume, pid_t *dissenter))
{
    if (!op || (callback && (!loop || !mode)))
        return paramErr;
    pthread_mutex_lock(&op->lock);
    bool used = op->kind && !op->complete;
    if (!used) {
        op->kind = kind;
        op->complete = op->cancelled = false;
        op->data = data;
        op->callback = callback;
        if (op->loop)
            CFRelease(op->loop);
        if (op->mode)
            CFRelease(op->mode);
        op->loop = loop ? (CFRunLoopRef)CFRetain(loop) : NULL;
        op->mode = mode ? CFRetain(mode) : NULL;
    }
    pthread_mutex_unlock(&op->lock);
    if (used)
        return fBsyErr;
    atomic_fetch_add(&op->references, 1);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        FSVolumeRefNum volume = 0;
        pid_t dissenter = 0;
        OSStatus status = act(&volume, &dissenter);
        pthread_mutex_lock(&op->lock);
        op->status = status, op->volume = volume, op->dissenter = dissenter, op->complete = true;
        bool telling = op->callback && !op->cancelled;
        pthread_mutex_unlock(&op->lock);
        if (!telling) {
            let_go(op);
            return;
        }
        CFRunLoopPerformBlock(op->loop, op->mode, ^{
            if (!op->cancelled && kind == kAsyncMountInProgress)
                ((FSVolumeMountUPP)op->callback)(op, op->data, op->status, op->volume);
            else if (!op->cancelled)
                ((FSVolumeUnmountUPP)op->callback)(op, op->data, op->status, op->volume, op->dissenter);
            let_go(op);
        });
        CFRunLoopWakeUp(op->loop);
    });
    return noErr;
}

static OSStatus
status_of(FSVolumeOperation op, int kind, UInt32 *status, OSStatus *error, FSVolumeRefNum *volume, pid_t *dissenter, void **data)
{
    if (!op || op->kind != kind)
        return paramErr;
    pthread_mutex_lock(&op->lock);
    if (status)
        *status = (UInt32)(op->complete ? kind + 1 : kind);
    if (error)
        *error = op->complete ? op->status : noErr;
    if (volume)
        *volume = op->volume;
    if (dissenter)
        *dissenter = op->dissenter;
    if (data)
        *data = op->data;
    pthread_mutex_unlock(&op->lock);
    return noErr;
}

OSStatus
FSMountLocalVolumeAsync(CFStringRef disk, CFURLRef directory, FSVolumeOperation op, void *data, OptionBits flags, FSVolumeMountUPP callback, CFRunLoopRef loop, CFStringRef mode)
{
    if (!disk)
        return paramErr;
    CFRetain(disk);
    if (directory)
        CFRetain(directory);
    OSStatus begun = begin(op, kAsyncMountInProgress, data, (void *)callback, loop, mode, ^OSStatus(FSVolumeRefNum *volume, pid_t *dissenter) {
        OSStatus error = FSMountLocalVolumeSync(disk, directory, volume, flags);
        CFRelease(disk);
        if (directory)
            CFRelease(directory);
        return error;
    });
    if (begun) {
        CFRelease(disk);
        if (directory)
            CFRelease(directory);
    }
    return begun;
}

OSStatus
FSMountServerVolumeAsync(CFURLRef url, CFURLRef directory, CFStringRef user, CFStringRef password, FSVolumeOperation op, void *data, OptionBits flags, FSVolumeMountUPP callback,
                         CFRunLoopRef loop, CFStringRef mode)
{
    return op ? FSMountServerVolumeSync(url, directory, user, password, NULL, flags) : paramErr;
}

OSStatus
FSUnmountVolumeAsync(FSVolumeRefNum volume, OptionBits flags, FSVolumeOperation op, void *data, FSVolumeUnmountUPP callback, CFRunLoopRef loop, CFStringRef mode)
{
    return begin(op, kAsyncUnmountInProgress, data, (void *)callback, loop, mode, ^OSStatus(FSVolumeRefNum *which, pid_t *dissenter) {
        *which = volume;
        return FSUnmountVolumeSync(volume, flags, dissenter);
    });
}

OSStatus
FSEjectVolumeAsync(FSVolumeRefNum volume, OptionBits flags, FSVolumeOperation op, void *data, FSVolumeEjectUPP callback, CFRunLoopRef loop, CFStringRef mode)
{
    return begin(op, kAsyncEjectInProgress, data, (void *)callback, loop, mode, ^OSStatus(FSVolumeRefNum *which, pid_t *dissenter) {
        *which = volume;
        return FSEjectVolumeSync(volume, flags, dissenter);
    });
}

OSStatus FSGetAsyncMountStatus(FSVolumeOperation op, FSMountStatus *status, OSStatus *error, FSVolumeRefNum *volume, void **data) { return status_of(op, kAsyncMountInProgress, status, error, volume, NULL, data); }
OSStatus FSGetAsyncUnmountStatus(FSVolumeOperation op, FSUnmountStatus *status, OSStatus *error, FSVolumeRefNum *volume, pid_t *dissenter, void **data) { return status_of(op, kAsyncUnmountInProgress, status, error, volume, dissenter, data); }
OSStatus FSGetAsyncEjectStatus(FSVolumeOperation op, FSEjectStatus *status, OSStatus *error, FSVolumeRefNum *volume, pid_t *dissenter, void **data) { return status_of(op, kAsyncEjectInProgress, status, error, volume, dissenter, data); }

/* Nothing here can be purged: there are no caches that the system may empty, and no local snapshots. */
UInt64
CSDiskSpaceGetRecoveryEstimate(CFURLRef volumeURL)
{
    (void)volumeURL;
    return 0;
}

/* So this only tells whether there's enough already. */
void
CSDiskSpaceStartRecovery(CFURLRef volumeURL, UInt64 bytesNeeded, CSDiskSpaceRecoveryOptions options, CFUUIDRef *outOperationUUID,
                         dispatch_queue_t callbackQueue, CSDiskSpaceRecoveryCallback callback)
{
    (void)options;
    if (outOperationUUID)
        *outOperationUUID = CFUUIDCreate(NULL);
    char path[PATH_MAX];
    struct statfs volume;
    int error = 0;
    if (!volumeURL || !CFURLGetFileSystemRepresentation(volumeURL, true, (UInt8 *)path, sizeof path))
        error = EINVAL;
    else if (statfs(path, &volume))
        error = errno;
    UInt64 available = error ? 0 : (UInt64)volume.f_bavail * volume.f_bsize;
    if (!error && available < bytesNeeded)
        error = ENOSPC;
    if (!callback)
        return;
    dispatch_async(callbackQueue ?: dispatch_get_main_queue(), ^{
        CFErrorRef why = error ? CFErrorCreate(NULL, kCFErrorDomainPOSIX, error, NULL) : NULL;
        callback(!error, available, why);
        if (why)
            CFRelease(why);
    });
}

void CSDiskSpaceCancelRecovery(CFUUIDRef operationUUID) { (void)operationUUID; } /* (it's over as soon as it's begun) */
