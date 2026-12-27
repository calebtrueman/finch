/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * IOSurface.framework, Finch's: shared pixel buffers. A surface is a Mach memory object
 * laid out as Apple's are (rows aligned to 128 bytes, the allocation and each plane to
 * 16K pages), preceded by a page that describes it (width, height, formats, planes, the
 * modification seed, which processes use it) and by its attachments. IOSurfaceCreateMachPort
 * hands out the memory object; IOSurfaceLookupFromMachPort maps it, so a surface passes
 * between processes over Mach messages or XPC as Apple's does, and all of it but the lock
 * counts is shared. (Apple's locks don't keep other processes out either.) What a surface is
 * is read and checked once, when it is mapped: whoever else has it can't change it under us.
 *
 * IDs are looked up within the process, and, as Apple's, across processes for surfaces made
 * with kIOSurfaceIsGlobal, which the window server's Mach service keeps by ID while the
 * process that made them has them. IOSurfaceRef and the IOSurface class are the same object,
 * as with Apple's.
 */
#import <Foundation/Foundation.h>
#import <IOSurface/IOSurface.h>
#import <IOSurface/IOSurfaceObjC.h>
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <errno.h>
#include <signal.h>
#include <unistd.h>
#include <pthread.h>
#include <stdatomic.h>
#include <xpc/xpc.h>
#include "../WindowServer/FinchRSProtocol.h"

/* (libxpc's: a send right's type) */
extern const struct _xpc_type_s _xpc_type_mach_send;
#define XPC_TYPE_MACH_SEND (&_xpc_type_mach_send)

#define FINCH_INIT __attribute__((objc_method_family(init)))

enum {
    kPage = 16384,
    kRowAlignment = 128,
    kMaxPlanes = 5,
    kMaxDimension = 16384,
    kMagic = 0x46494F32, /* 'FIO2' */
    kAttachments = 16 * kPage, /* room for them, as a property list (memory only once it's used) */
    kPixels = kPage + kAttachments,
    kUsers = 64,
};

typedef struct {
    uint64_t width, height, bytesPerElement, bytesPerRow, elementWidth, elementHeight, offset, size;
} Plane;

/* The first page: what a surface is, and what its processes share. */
typedef struct {
    uint32_t magic;
    uint32_t pixelFormat;
    uint64_t width, height, bytesPerElement, bytesPerRow, elementWidth, elementHeight, allocSize;
    uint32_t planeCount;
    uint32_t pixelSizeCastingAllowed;
    Plane planes[kMaxPlanes];
    uint32_t cacheMode;
    uint32_t surfaceID;
    uint64_t unique; /* (IDs are 32 bits; this tells surfaces apart) */
    /* what changes */
    _Atomic uint32_t seed;
    _Atomic uint32_t purgeable;
    _Atomic int32_t users[kUsers];       /* the processes that hold a use count */
    _Atomic uint32_t attachmentsVersion; /* odd while they're written */
    _Atomic int32_t attachmentsWriter;   /* the process that writes them */
    _Atomic uint32_t attachmentsLength;
} Header;

static CFTypeID surface_type;

typedef struct {
    CFIndex version;
    const char *className;
    void (*init)(CFTypeRef);
    CFTypeRef (*copy)(CFAllocatorRef, CFTypeRef);
    void (*finalize)(CFTypeRef);
    Boolean (*equal)(CFTypeRef, CFTypeRef);
    CFHashCode (*hash)(CFTypeRef);
    CFStringRef (*copyFormattingDesc)(CFTypeRef, CFDictionaryRef);
    CFStringRef (*copyDebugDesc)(CFTypeRef);
    void (*reclaim)(CFTypeRef);
    uint32_t (*refcount)(intptr_t, CFTypeRef);
    uintptr_t requiredAlignment;
} CFRuntimeClass;
extern CFTypeID _CFRuntimeRegisterClass(const CFRuntimeClass *cls);

CFTypeID
IOSurfaceGetTypeID(void)
{
    static dispatch_once_t once;
    static const CFRuntimeClass cls = {0, "IOSurface", NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, 0};
    dispatch_once(&once, ^{
      surface_type = _CFRuntimeRegisterClass(&cls);
    });
    return surface_type;
}

/* This process's surfaces, by ID: the use count this process holds on each (shared by
   all its objects for that surface, as Apple's is), how many objects it has, and one of
   them (for IOSurfaceLookup). */
typedef struct {
    int32_t useCount;
    int32_t objects;
    void *all; /* an NSHashTable of the objects, weak */
} Local;
static NSMutableDictionary<NSNumber *, NSValue *> *locals;
static pthread_mutex_t id_lock = PTHREAD_MUTEX_INITIALIZER;

static Local *
local(uint64_t surfaceID, BOOL make)
{
    if (!locals)
        locals = [NSMutableDictionary dictionary];
    NSValue *v = locals[@(surfaceID)];
    if (!v && make) {
        Local *l = calloc(1, sizeof *l);
        l->all = (__bridge_retained void *)[NSHashTable weakObjectsHashTable];
        v = [NSValue valueWithPointer:l];
        locals[@(surfaceID)] = v;
    }
    return v.pointerValue;
}

@interface IOSurface () {
  @public
    Header _what;        /* what the surface is, checked */
    Header *_shared;     /* the mapping's first page: only for what changes */
    uint8_t *_base;      /* the pixels */
    mach_vm_size_t _mapSize;
    mach_port_t _entry;  /* the memory object */
    IOSurfaceID _id;
    int _locks;
    BOOL _global;        /* registered with the server by this process */
    NSMutableDictionary *_values; /* attachments that can't be shared: not property lists, or too big */
    pthread_mutex_t _lock;
}
- (instancetype)_finchInitWithEntry:(mach_port_t)entry size:(mach_vm_size_t)size FINCH_INIT;
@end

static size_t
round_up(size_t v, size_t a)
{
    return a ? (v + a - 1) / a * a : v;
}

static size_t
number(CFDictionaryRef d, CFStringRef key, size_t fallback)
{
    CFTypeRef v = d ? CFDictionaryGetValue(d, key) : NULL;
    long long n;
    if (v && CFGetTypeID(v) == CFNumberGetTypeID() && CFNumberGetValue(v, kCFNumberLongLongType, &n) && n >= 0)
        return (size_t)n;
    return fallback;
}

/* --- surfaces looked up by ID in other processes: the window server's service has them --- */

static mach_port_t
server(BOOL connect)
{
    static mach_port_t connection;
    static pthread_mutex_t m = PTHREAD_MUTEX_INITIALIZER;
    pthread_mutex_lock(&m);
    if (!connection && connect) {
        /* (nothing is sent to it: a port that is never read) */
        mach_port_t notify = MACH_PORT_NULL;
        if (mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &notify) == KERN_SUCCESS && !(connection = FRSConnect(notify)))
            mach_port_mod_refs(mach_task_self(), notify, MACH_PORT_RIGHT_RECEIVE, -1);
    }
    mach_port_t c = connection;
    pthread_mutex_unlock(&m);
    return c;
}

static void
share_by_id(IOSurface *s)
{
    mach_port_t to = server(YES);
    if (!to)
        return;
    FRSMessage m;
    FRSReceived r;
    FRSPrepare(&m, FRS_REGISTER_SURFACE);
    m.context = s->_id;
    m.port.name = s->_entry;
    if (FRSCall(&m, to, &r)) { /* (answered, so that whoever is told the ID next finds it) */
        s->_global = r.m.flags != 0;
        mach_msg_destroy(&r.m.head);
    }
}

static mach_port_t
global_surface(IOSurfaceID surfaceID)
{
    mach_port_t to = server(YES);
    FRSMessage m;
    FRSReceived r;
    if (!to)
        return MACH_PORT_NULL;
    FRSPrepare(&m, FRS_LOOKUP_SURFACE);
    m.context = surfaceID;
    return FRSCall(&m, to, &r) ? r.m.port.name : MACH_PORT_NULL;
}

/* A new surface for these properties (Apple's rules for what's left out). */
IOSurfaceRef
IOSurfaceCreate(CFDictionaryRef properties)
{
    Header h;
    memset(&h, 0, sizeof h);
    h.magic = kMagic;
    h.width = number(properties, kIOSurfaceWidth, 0);
    h.height = number(properties, kIOSurfaceHeight, 0);
    h.bytesPerElement = number(properties, kIOSurfaceBytesPerElement, 1);
    h.elementWidth = number(properties, kIOSurfaceElementWidth, 1) ?: 1;
    h.elementHeight = number(properties, kIOSurfaceElementHeight, 1) ?: 1;
    h.pixelFormat = (uint32_t)number(properties, kIOSurfacePixelFormat, 0);
    h.cacheMode = (uint32_t)number(properties, kIOSurfaceCacheMode, 0);
    CFTypeRef cast = properties ? CFDictionaryGetValue(properties, kIOSurfacePixelSizeCastingAllowed) : NULL;
    h.pixelSizeCastingAllowed = cast ? CFBooleanGetValue(cast) : 1;
    /* (Apple's makes surfaces past the reported maximum; only nonsense is refused) */
    if (!h.width || !h.height || h.width > (1u << 24) || h.height > (1u << 24))
        return NULL;
    size_t offset = number(properties, kIOSurfaceOffset, 0);
    CFArrayRef planes = properties ? CFDictionaryGetValue(properties, kIOSurfacePlaneInfo) : NULL;
    size_t end;
    if (planes && CFGetTypeID(planes) == CFArrayGetTypeID() && CFArrayGetCount(planes) > 0) {
        h.planeCount = (uint32_t)MIN(CFArrayGetCount(planes), kMaxPlanes);
        size_t at = round_up(offset, kPage);
        for (uint32_t i = 0; i < h.planeCount; i++) {
            CFDictionaryRef p = CFArrayGetValueAtIndex(planes, i);
            Plane *pl = &h.planes[i];
            pl->width = number(p, kIOSurfacePlaneWidth, h.width);
            pl->height = number(p, kIOSurfacePlaneHeight, h.height);
            pl->bytesPerElement = number(p, kIOSurfacePlaneBytesPerElement, 1);
            pl->elementWidth = number(p, kIOSurfacePlaneElementWidth, 1) ?: 1;
            pl->elementHeight = number(p, kIOSurfacePlaneElementHeight, 1) ?: 1;
            size_t rowElements = (pl->width + pl->elementWidth - 1) / pl->elementWidth;
            pl->bytesPerRow = number(p, kIOSurfacePlaneBytesPerRow, round_up(rowElements * pl->bytesPerElement, kRowAlignment));
            pl->offset = number(p, kIOSurfacePlaneOffset, at);
            pl->size = number(p, kIOSurfacePlaneSize, pl->bytesPerRow * ((pl->height + pl->elementHeight - 1) / pl->elementHeight));
            at = round_up(pl->offset + pl->size, kPage);
        }
        /* (a planar surface's own row figures are its first plane's) */
        h.bytesPerElement = h.planes[0].bytesPerElement;
        h.bytesPerRow = h.planes[0].bytesPerRow;
        end = at;
    } else {
        size_t rowElements = (h.width + h.elementWidth - 1) / h.elementWidth;
        h.bytesPerRow = number(properties, kIOSurfaceBytesPerRow, round_up(rowElements * h.bytesPerElement, kRowAlignment));
        end = offset + h.bytesPerRow * ((h.height + h.elementHeight - 1) / h.elementHeight);
    }
    h.allocSize = number(properties, kIOSurfaceAllocSize, round_up(end, kPage));
    if (h.allocSize < end)
        return NULL;

    mach_vm_size_t size = kPixels + round_up(h.allocSize, kPage);
    memory_object_size_t entrySize = size;
    mach_port_t entry = MACH_PORT_NULL;
    if (mach_make_memory_entry_64(mach_task_self(), &entrySize, 0, MAP_MEM_NAMED_CREATE | VM_PROT_READ | VM_PROT_WRITE, &entry,
                                  MACH_PORT_NULL) != KERN_SUCCESS)
        return NULL;
    mach_vm_address_t addr = 0;
    if (entrySize < size || mach_vm_map(mach_task_self(), &addr, kPage, 0, VM_FLAGS_ANYWHERE, entry, 0, FALSE, VM_PROT_READ | VM_PROT_WRITE,
                                        VM_PROT_READ | VM_PROT_WRITE, VM_INHERIT_NONE) != KERN_SUCCESS) {
        mach_port_deallocate(mach_task_self(), entry);
        return NULL;
    }
    h.surfaceID = arc4random_uniform(0x7ffffffe) + 1;
    arc4random_buf(&h.unique, sizeof h.unique);
    memcpy((void *)addr, &h, sizeof h);
    mach_vm_deallocate(mach_task_self(), addr, kPage);
    IOSurface *s = [[IOSurface alloc] _finchInitWithEntry:entry size:size];
    if (!s)
        return NULL;
    CFStringRef name = properties ? CFDictionaryGetValue(properties, kIOSurfaceName) : NULL;
    if (name)
        IOSurfaceSetValue((__bridge IOSurfaceRef)s, kIOSurfaceName, name);
    CFTypeRef global = properties ? CFDictionaryGetValue(properties, CFSTR("IOSurfaceIsGlobal")) : NULL;
    if (global && CFGetTypeID(global) == CFBooleanGetTypeID() && CFBooleanGetValue(global))
        share_by_id(s);
    return (__bridge_retained IOSurfaceRef)s;
}

/* Whether a surface's description holds together in a mapping of that size. */
static BOOL
sound(const Header *h, mach_vm_size_t size)
{
    if (h->magic != kMagic || !h->width || !h->height || h->width > (1u << 24) || h->height > (1u << 24) || h->planeCount > kMaxPlanes ||
        !h->elementWidth || !h->elementHeight || size < kPixels || h->allocSize > size - kPixels)
        return NO;
    if (!h->planeCount)
        return h->bytesPerRow <= h->allocSize && h->bytesPerRow * ((h->height + h->elementHeight - 1) / h->elementHeight) <= h->allocSize;
    for (uint32_t i = 0; i < h->planeCount; i++) {
        const Plane *p = &h->planes[i];
        if (!p->elementWidth || !p->elementHeight || p->offset > h->allocSize || p->height > (1u << 24) || p->bytesPerRow > h->allocSize ||
            p->bytesPerRow * ((p->height + p->elementHeight - 1) / p->elementHeight) > h->allocSize - p->offset)
            return NO;
    }
    return YES;
}

IOSurfaceRef
IOSurfaceLookupFromMachPort(mach_port_t port)
{
    if (!MACH_PORT_VALID(port))
        return NULL;
    /* (the first page says how big the rest is) */
    mach_vm_address_t addr = 0;
    if (mach_vm_map(mach_task_self(), &addr, kPage, 0, VM_FLAGS_ANYWHERE, port, 0, FALSE, VM_PROT_READ, VM_PROT_READ,
                    VM_INHERIT_NONE) != KERN_SUCCESS)
        return NULL;
    Header h = *(Header *)addr;
    mach_vm_deallocate(mach_task_self(), addr, kPage);
    if (h.magic != kMagic || h.allocSize > (1ull << 38)) /* (times a height of 2^24 it fits 64 bits) */
        return NULL;
    mach_port_mod_refs(mach_task_self(), port, MACH_PORT_RIGHT_SEND, 1);
    IOSurface *s = [[IOSurface alloc] _finchInitWithEntry:port size:kPixels + round_up(h.allocSize, kPage)];
    return s ? (__bridge_retained IOSurfaceRef)s : NULL;
}

mach_port_t
IOSurfaceCreateMachPort(IOSurfaceRef buffer)
{
    IOSurface *s = (__bridge IOSurface *)buffer;
    mach_port_mod_refs(mach_task_self(), s->_entry, MACH_PORT_RIGHT_SEND, 1);
    return s->_entry;
}

xpc_object_t
IOSurfaceCreateXPCObject(IOSurfaceRef aSurface)
{
    extern xpc_object_t xpc_mach_send_create(mach_port_t port);
    IOSurface *s = (__bridge IOSurface *)aSurface;
    return xpc_mach_send_create(s->_entry);
}

IOSurfaceRef
IOSurfaceLookupFromXPCObject(xpc_object_t xobj)
{
    extern mach_port_t xpc_mach_send_copy_right(xpc_object_t xsend);
    mach_port_t port = xpc_mach_send_copy_right(xobj);
    IOSurfaceRef s = IOSurfaceLookupFromMachPort(port);
    if (MACH_PORT_VALID(port))
        mach_port_deallocate(mach_task_self(), port);
    return s;
}

IOSurfaceRef
IOSurfaceLookup(IOSurfaceID csid)
{
    mach_port_t entry = MACH_PORT_NULL;
    pthread_mutex_lock(&id_lock);
    @autoreleasepool { /* (which looking at a surface puts it in) */
        for (NSValue *v in locals.objectEnumerator) {
            IOSurface *s = [(__bridge NSHashTable *)((Local *)v.pointerValue)->all anyObject];
            if (s && s->_id == csid) {
                entry = s->_entry;
                mach_port_mod_refs(mach_task_self(), entry, MACH_PORT_RIGHT_SEND, 1);
                break;
            }
        }
    }
    pthread_mutex_unlock(&id_lock);
    if (!MACH_PORT_VALID(entry) && csid)
        entry = global_surface(csid);
    if (!MACH_PORT_VALID(entry))
        return NULL;
    IOSurfaceRef r = IOSurfaceLookupFromMachPort(entry);
    mach_port_deallocate(mach_task_self(), entry);
    return r;
}

#define S ((__bridge IOSurface *)buffer)
#define H (&S->_what)
#define SHARED (S->_shared)

IOSurfaceID IOSurfaceGetID(IOSurfaceRef buffer) { return S->_id; }
size_t IOSurfaceGetAllocSize(IOSurfaceRef buffer) { return (size_t)H->allocSize; }
size_t IOSurfaceGetWidth(IOSurfaceRef buffer) { return (size_t)H->width; }
size_t IOSurfaceGetHeight(IOSurfaceRef buffer) { return (size_t)H->height; }
size_t IOSurfaceGetBytesPerElement(IOSurfaceRef buffer) { return (size_t)H->bytesPerElement; }
size_t IOSurfaceGetBytesPerRow(IOSurfaceRef buffer) { return (size_t)H->bytesPerRow; }
void *IOSurfaceGetBaseAddress(IOSurfaceRef buffer) { return S->_base; }
size_t IOSurfaceGetElementWidth(IOSurfaceRef buffer) { return (size_t)H->elementWidth; }
size_t IOSurfaceGetElementHeight(IOSurfaceRef buffer) { return (size_t)H->elementHeight; }
OSType IOSurfaceGetPixelFormat(IOSurfaceRef buffer) { return H->pixelFormat; }
uint32_t IOSurfaceGetSeed(IOSurfaceRef buffer) { return atomic_load(&SHARED->seed); }
size_t IOSurfaceGetPlaneCount(IOSurfaceRef buffer) { return H->planeCount; }
Boolean IOSurfaceAllowsPixelSizeCasting(IOSurfaceRef buffer) { return H->pixelSizeCastingAllowed != 0; }
IOSurfaceSubsampling IOSurfaceGetSubsampling(IOSurfaceRef buffer) { return kIOSurfaceSubsamplingUnknown; }

static const Plane *
plane(IOSurfaceRef buffer, size_t i)
{
    return i < H->planeCount ? &H->planes[i] : NULL;
}

/* (plane 0 of a surface without planes is the surface itself, as with Apple's) */
#define PLANE_FIELD(fn, field, whole)                                     \
    size_t fn(IOSurfaceRef buffer, size_t planeIndex)                     \
    {                                                                     \
        const Plane *p = plane(buffer, planeIndex);                       \
        return p ? (size_t)p->field : (planeIndex == 0 ? (size_t)(whole) : 0); \
    }
PLANE_FIELD(IOSurfaceGetWidthOfPlane, width, H->width)
PLANE_FIELD(IOSurfaceGetHeightOfPlane, height, H->height)
PLANE_FIELD(IOSurfaceGetBytesPerElementOfPlane, bytesPerElement, H->bytesPerElement)
PLANE_FIELD(IOSurfaceGetBytesPerRowOfPlane, bytesPerRow, H->bytesPerRow)
PLANE_FIELD(IOSurfaceGetElementWidthOfPlane, elementWidth, H->elementWidth)
PLANE_FIELD(IOSurfaceGetElementHeightOfPlane, elementHeight, H->elementHeight)
PLANE_FIELD(IOSurfaceGetSizeOfPlane, size, H->allocSize)

void *
IOSurfaceGetBaseAddressOfPlane(IOSurfaceRef buffer, size_t planeIndex)
{
    const Plane *p = plane(buffer, planeIndex);
    return p ? S->_base + p->offset : (planeIndex == 0 ? S->_base : NULL);
}

/* Components: Apple's describe them for the formats it knows; with none described, a plane
   has none. */
size_t IOSurfaceGetNumberOfComponentsOfPlane(IOSurfaceRef buffer, size_t planeIndex) { return 0; }
IOSurfaceComponentName IOSurfaceGetNameOfComponentOfPlane(IOSurfaceRef buffer, size_t p, size_t c) { return kIOSurfaceComponentNameUnknown; }
IOSurfaceComponentType IOSurfaceGetTypeOfComponentOfPlane(IOSurfaceRef buffer, size_t p, size_t c) { return kIOSurfaceComponentTypeUnknown; }
IOSurfaceComponentRange IOSurfaceGetRangeOfComponentOfPlane(IOSurfaceRef buffer, size_t p, size_t c) { return kIOSurfaceComponentRangeUnknown; }
size_t IOSurfaceGetBitDepthOfComponentOfPlane(IOSurfaceRef buffer, size_t p, size_t c) { return 0; }
size_t IOSurfaceGetBitOffsetOfComponentOfPlane(IOSurfaceRef buffer, size_t p, size_t c) { return 0; }

/* Locking marks CPU access; a lock for writing moves the seed on, as Apple's does. */
kern_return_t
IOSurfaceLock(IOSurfaceRef buffer, IOSurfaceLockOptions options, uint32_t *seed)
{
    pthread_mutex_lock(&S->_lock);
    S->_locks++;
    pthread_mutex_unlock(&S->_lock);
    if (!(options & kIOSurfaceLockReadOnly))
        atomic_fetch_add(&SHARED->seed, 1);
    if (seed)
        *seed = atomic_load(&SHARED->seed);
    return KERN_SUCCESS;
}

kern_return_t
IOSurfaceUnlock(IOSurfaceRef buffer, IOSurfaceLockOptions options, uint32_t *seed)
{
    pthread_mutex_lock(&S->_lock);
    BOOL locked = S->_locks > 0;
    if (locked)
        S->_locks--;
    pthread_mutex_unlock(&S->_lock);
    if (!locked)
        return (kern_return_t)0xe00002c2; /* kIOReturnBadArgument */
    if (seed)
        *seed = atomic_load(&SHARED->seed);
    return KERN_SUCCESS;
}

/* --- attachments: a property list after the first page, for every process that has the surface --- */

/* The shared ones. A writer in the middle is waited for, though not for ever: it may have died. */
static NSDictionary *
shared_values(IOSurface *s)
{
    Header *h = s->_shared;
    for (int i = 0; i < 1000; i++) {
        uint32_t version = atomic_load(&h->attachmentsVersion), length = atomic_load(&h->attachmentsLength);
        if (!(version & 1)) {
            if (!length || length > kAttachments)
                return @{};
            NSData *d = [NSData dataWithBytes:(uint8_t *)h + kPage length:length];
            if (atomic_load(&h->attachmentsVersion) == version) {
                id all = [NSPropertyListSerialization propertyListWithData:d options:0 format:NULL error:NULL];
                return [all isKindOfClass:[NSDictionary class]] ? all : @{};
            }
        }
        usleep(100);
    }
    return @{};
}

/* Whether a process is there (one we may not signal is). */
static BOOL
alive(pid_t pid)
{
    return pid == getpid() || kill(pid, 0) == 0 || errno != ESRCH;
}

/* Changes them: the block has a copy to change, and says whether it did. */
static void
change_values(IOSurface *s, BOOL (^change)(NSMutableDictionary *all))
{
    Header *h = s->_shared;
    int32_t me = getpid();
    pthread_mutex_lock(&s->_lock);
    for (int i = 0;; i++) {
        int32_t writer = 0;
        if (atomic_compare_exchange_strong(&h->attachmentsWriter, &writer, me))
            break;
        /* (this process's threads may have other objects for the surface, so its own pid is a writer too) */
        if (i > 10000 || !alive(writer)) {
            if (atomic_compare_exchange_strong(&h->attachmentsWriter, &writer, me)) {
                if (atomic_load(&h->attachmentsVersion) & 1) { /* it was stopped halfway */
                    atomic_store(&h->attachmentsLength, 0);
                    atomic_fetch_add(&h->attachmentsVersion, 1);
                }
                break;
            }
        }
        usleep(100);
    }
    NSMutableDictionary *all = [shared_values(s) mutableCopy];
    if (change(all)) {
        NSData *d = all.count ? [NSPropertyListSerialization dataWithPropertyList:all format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL]
                              : [NSData data];
        if (d && d.length <= kAttachments) {
            atomic_fetch_add(&h->attachmentsVersion, 1);
            memcpy((uint8_t *)h + kPage, d.bytes, d.length);
            atomic_store(&h->attachmentsLength, (uint32_t)d.length);
            atomic_fetch_add(&h->attachmentsVersion, 1);
        }
    }
    atomic_store(&h->attachmentsWriter, 0);
    pthread_mutex_unlock(&s->_lock);
}

/* Whether a value can go to other processes. (Apple's makes others a string that says they can't;
   here they stay with this object.) */
static BOOL
shareable(id value)
{
    if (![NSPropertyListSerialization propertyList:value isValidForFormat:NSPropertyListBinaryFormat_v1_0])
        return NO;
    return ![value isKindOfClass:[NSData class]] || [value length] < kAttachments / 2;
}

static BOOL
put_value(IOSurface *s, NSMutableDictionary *all, NSString *key, id value)
{
    if (shareable(value)) {
        [s->_values removeObjectForKey:key];
        all[key] = value;
        return YES;
    }
    s->_values[key] = value;
    BOOL had = all[key] != nil;
    [all removeObjectForKey:key];
    return had;
}

void
IOSurfaceSetValue(IOSurfaceRef buffer, CFStringRef key, CFTypeRef value)
{
    if (key && value)
        change_values(S, ^BOOL(NSMutableDictionary *all) {
          return put_value(S, all, (__bridge NSString *)key, (__bridge id)value);
        });
}

CFDictionaryRef
IOSurfaceCopyAllValues(IOSurfaceRef buffer)
{
    NSMutableDictionary *d = [shared_values(S) mutableCopy];
    pthread_mutex_lock(&S->_lock);
    [d addEntriesFromDictionary:S->_values];
    pthread_mutex_unlock(&S->_lock);
    return CFBridgingRetain(d);
}

CFTypeRef
IOSurfaceCopyValue(IOSurfaceRef buffer, CFStringRef key)
{
    if (!key)
        return NULL;
    pthread_mutex_lock(&S->_lock);
    id v = S->_values[(__bridge NSString *)key];
    pthread_mutex_unlock(&S->_lock);
    if (!v && atomic_load(&SHARED->attachmentsLength))
        v = shared_values(S)[(__bridge NSString *)key];
    return v ? CFBridgingRetain(v) : NULL;
}

void
IOSurfaceRemoveValue(IOSurfaceRef buffer, CFStringRef key)
{
    if (key)
        change_values(S, ^BOOL(NSMutableDictionary *all) {
          [S->_values removeObjectForKey:(__bridge NSString *)key];
          BOOL had = all[(__bridge NSString *)key] != nil;
          [all removeObjectForKey:(__bridge NSString *)key];
          return had;
        });
}

void
IOSurfaceSetValues(IOSurfaceRef buffer, CFDictionaryRef keysAndValues)
{
    change_values(S, ^BOOL(NSMutableDictionary *all) {
      __block BOOL changed = NO;
      [(__bridge NSDictionary *)keysAndValues enumerateKeysAndObjectsUsingBlock:^(id key, id value, BOOL *stop) {
        changed |= put_value(S, all, key, value);
      }];
      return changed;
    });
}

void
IOSurfaceRemoveAllValues(IOSurfaceRef buffer)
{
    change_values(S, ^BOOL(NSMutableDictionary *all) {
      [S->_values removeAllObjects];
      [all removeAllObjects];
      return YES;
    });
}

/* --- use counts: this process's, and every process's (in the shared page) --- */

static void
mark_used(IOSurface *s, BOOL used)
{
    int32_t me = getpid(), other;
    for (int i = 0; i < kUsers; i++) {
        _Atomic int32_t *slot = &s->_shared->users[i];
        other = used ? 0 : me;
        if (atomic_compare_exchange_strong(slot, &other, used ? me : 0))
            return;
        if (used && !alive(other) && atomic_compare_exchange_strong(slot, &other, me)) /* (a dead process's) */
            return;
    }
}

void
IOSurfaceIncrementUseCount(IOSurfaceRef buffer)
{
    pthread_mutex_lock(&id_lock);
    if (local(H->unique, YES)->useCount++ == 0)
        mark_used(S, YES);
    pthread_mutex_unlock(&id_lock);
}

void
IOSurfaceDecrementUseCount(IOSurfaceRef buffer)
{
    pthread_mutex_lock(&id_lock);
    Local *l = local(H->unique, YES);
    if (l->useCount > 0 && --l->useCount == 0)
        mark_used(S, NO);
    pthread_mutex_unlock(&id_lock);
}

int32_t
IOSurfaceGetUseCount(IOSurfaceRef buffer)
{
    pthread_mutex_lock(&id_lock);
    int32_t n = local(H->unique, YES)->useCount;
    pthread_mutex_unlock(&id_lock);
    return n;
}

/* In use: some process that is still there holds a use count, or a port made for the surface is
   still out (here: send rights beyond those this process's objects hold). */
Boolean
IOSurfaceIsInUse(IOSurfaceRef buffer)
{
    for (int i = 0; i < kUsers; i++) {
        int32_t pid = atomic_load(&SHARED->users[i]);
        if (!pid)
            continue;
        if (alive(pid))
            return true;
        atomic_compare_exchange_strong(&SHARED->users[i], &pid, 0);
    }
    mach_port_urefs_t refs = 0;
    mach_port_get_refs(mach_task_self(), S->_entry, MACH_PORT_RIGHT_SEND, &refs);
    pthread_mutex_lock(&id_lock);
    int32_t objects = local(H->unique, YES)->objects;
    pthread_mutex_unlock(&id_lock);
    return (int32_t)refs > objects;
}

/* --- limits and alignment, Apple's --- */

size_t
IOSurfaceGetPropertyMaximum(CFStringRef property)
{
    if (CFEqual(property, kIOSurfaceWidth) || CFEqual(property, kIOSurfaceHeight))
        return kMaxDimension;
    if (CFEqual(property, kIOSurfaceBytesPerRow))
        return kMaxDimension * 16;
    if (CFEqual(property, kIOSurfaceBytesPerElement))
        return 16;
    if (CFEqual(property, kIOSurfaceElementWidth) || CFEqual(property, kIOSurfaceElementHeight))
        return 8;
    return SIZE_MAX;
}

size_t
IOSurfaceGetPropertyAlignment(CFStringRef property)
{
    if (CFEqual(property, kIOSurfaceBytesPerRow) || CFEqual(property, kIOSurfacePlaneBytesPerRow))
        return kRowAlignment;
    if (CFEqual(property, kIOSurfaceOffset) || CFEqual(property, kIOSurfacePlaneOffset))
        return kPage;
    return 1;
}

size_t
IOSurfaceAlignProperty(CFStringRef property, size_t value)
{
    return round_up(value, IOSurfaceGetPropertyAlignment(property));
}

/* --- purgeability and ownership: memory stays as it is --- */

kern_return_t
IOSurfaceSetPurgeable(IOSurfaceRef buffer, uint32_t newState, uint32_t *oldState)
{
    uint32_t old = atomic_load(&SHARED->purgeable);
    if (newState != kIOSurfacePurgeableKeepCurrent)
        atomic_store(&SHARED->purgeable, newState);
    if (oldState)
        *oldState = old;
    return KERN_SUCCESS;
}

kern_return_t IOSurfaceSetOwnership(IOSurfaceRef buffer, task_t newOwner, int newLedgerTag, uint32_t newLedgerOptions) { return KERN_SUCCESS; }
kern_return_t IOSurfaceSetOwnershipIdentity(IOSurfaceRef buffer, task_id_token_t token, int newLedgerTag, uint32_t newLedgerOptions) { return KERN_SUCCESS; }

/* --- the object --- */

@implementation IOSurface

+ (BOOL)supportsSecureCoding { return YES; }

- (instancetype)_finchInitWithEntry:(mach_port_t)entry size:(mach_vm_size_t)size
{
    if (!(self = [super init]))
        return nil;
    mach_vm_address_t addr = 0;
    if (mach_vm_map(mach_task_self(), &addr, size, 0, VM_FLAGS_ANYWHERE, entry, 0, FALSE, VM_PROT_READ | VM_PROT_WRITE,
                    VM_PROT_READ | VM_PROT_WRITE, VM_INHERIT_NONE) != KERN_SUCCESS)
        addr = 0;
    if (addr)
        memcpy(&_what, (void *)addr, sizeof _what);
    if (!addr || !sound(&_what, size)) { /* (or whoever shares it changed it since its size was read) */
        if (addr)
            mach_vm_deallocate(mach_task_self(), addr, size);
        mach_port_deallocate(mach_task_self(), entry);
        return nil;
    }
    _shared = (Header *)addr;
    _base = (uint8_t *)addr + kPixels;
    _mapSize = size;
    _entry = entry;
    _values = [NSMutableDictionary dictionary];
    pthread_mutex_init(&_lock, NULL);
    _id = _what.surfaceID;
    pthread_mutex_lock(&id_lock);
    Local *l = local(_what.unique, YES);
    l->objects++;
    [(__bridge NSHashTable *)l->all addObject:self];
    pthread_mutex_unlock(&id_lock);
    return self;
}

- (instancetype)initWithProperties:(NSDictionary *)properties
{
    return (__bridge_transfer IOSurface *)IOSurfaceCreate((__bridge CFDictionaryRef)properties);
}

- (void)dealloc
{
    if (!_shared) /* (one that couldn't be mapped) */
        return;
    if (_global) {
        FRSMessage m;
        FRSPrepare(&m, FRS_UNREGISTER_SURFACE);
        m.context = _id;
        FRSSend(&m, server(NO), MACH_PORT_NULL, 100);
    }
    pthread_mutex_lock(&id_lock);
    Local *l = local(_what.unique, NO);
    if (l && --l->objects == 0) {
        /* (the process's last object: its use count goes with it) */
        if (l->useCount > 0)
            mark_used(self, NO);
        [locals removeObjectForKey:@(_what.unique)];
        CFRelease(l->all);
        free(l);
    } else if (l) {
        [(__bridge NSHashTable *)l->all removeObject:self];
    }
    pthread_mutex_unlock(&id_lock);
    mach_vm_deallocate(mach_task_self(), (mach_vm_address_t)_shared, _mapSize);
    mach_port_deallocate(mach_task_self(), _entry);
    pthread_mutex_destroy(&_lock);
}

- (CFTypeID)_cfTypeID { return IOSurfaceGetTypeID(); }

#define REF ((__bridge IOSurfaceRef)self)
- (kern_return_t)lockWithOptions:(IOSurfaceLockOptions)options seed:(uint32_t *)seed { return IOSurfaceLock(REF, options, seed); }
- (kern_return_t)unlockWithOptions:(IOSurfaceLockOptions)options seed:(uint32_t *)seed { return IOSurfaceUnlock(REF, options, seed); }
- (NSInteger)allocationSize { return (NSInteger)IOSurfaceGetAllocSize(REF); }
- (NSInteger)width { return (NSInteger)IOSurfaceGetWidth(REF); }
- (NSInteger)height { return (NSInteger)IOSurfaceGetHeight(REF); }
- (void *)baseAddress { return IOSurfaceGetBaseAddress(REF); }
- (OSType)pixelFormat { return IOSurfaceGetPixelFormat(REF); }
- (NSInteger)bytesPerRow { return (NSInteger)IOSurfaceGetBytesPerRow(REF); }
- (NSInteger)bytesPerElement { return (NSInteger)IOSurfaceGetBytesPerElement(REF); }
- (NSInteger)elementWidth { return (NSInteger)IOSurfaceGetElementWidth(REF); }
- (NSInteger)elementHeight { return (NSInteger)IOSurfaceGetElementHeight(REF); }
- (uint32_t)surfaceID { return IOSurfaceGetID(REF); }
- (uint32_t)seed { return IOSurfaceGetSeed(REF); }
- (NSUInteger)planeCount { return IOSurfaceGetPlaneCount(REF); }
- (NSInteger)widthOfPlaneAtIndex:(NSUInteger)i { return (NSInteger)IOSurfaceGetWidthOfPlane(REF, i); }
- (NSInteger)heightOfPlaneAtIndex:(NSUInteger)i { return (NSInteger)IOSurfaceGetHeightOfPlane(REF, i); }
- (NSInteger)bytesPerRowOfPlaneAtIndex:(NSUInteger)i { return (NSInteger)IOSurfaceGetBytesPerRowOfPlane(REF, i); }
- (NSInteger)bytesPerElementOfPlaneAtIndex:(NSUInteger)i { return (NSInteger)IOSurfaceGetBytesPerElementOfPlane(REF, i); }
- (NSInteger)elementWidthOfPlaneAtIndex:(NSUInteger)i { return (NSInteger)IOSurfaceGetElementWidthOfPlane(REF, i); }
- (NSInteger)elementHeightOfPlaneAtIndex:(NSUInteger)i { return (NSInteger)IOSurfaceGetElementHeightOfPlane(REF, i); }
- (void *)baseAddressOfPlaneAtIndex:(NSUInteger)i { return IOSurfaceGetBaseAddressOfPlane(REF, i); }
- (void)setAttachment:(id)anObject forKey:(NSString *)key { IOSurfaceSetValue(REF, (__bridge CFStringRef)key, (__bridge CFTypeRef)anObject); }
- (id)attachmentForKey:(NSString *)key { return CFBridgingRelease(IOSurfaceCopyValue(REF, (__bridge CFStringRef)key)); }
- (void)removeAttachmentForKey:(NSString *)key { IOSurfaceRemoveValue(REF, (__bridge CFStringRef)key); }
- (void)setAllAttachments:(NSDictionary *)dict { IOSurfaceSetValues(REF, (__bridge CFDictionaryRef)dict); }
- (NSDictionary *)allAttachments { return CFBridgingRelease(IOSurfaceCopyAllValues(REF)); }
- (void)removeAllAttachments { IOSurfaceRemoveAllValues(REF); }
- (BOOL)isInUse { return IOSurfaceIsInUse(REF); }
- (void)incrementUseCount { IOSurfaceIncrementUseCount(REF); }
- (void)decrementUseCount { IOSurfaceDecrementUseCount(REF); }
- (int32_t)localUseCount { return IOSurfaceGetUseCount(REF); }
- (BOOL)allowsPixelSizeCasting { return IOSurfaceAllowsPixelSizeCasting(REF); }
- (kern_return_t)setPurgeable:(IOSurfacePurgeabilityState)newState oldState:(IOSurfacePurgeabilityState *)oldState
{
    return IOSurfaceSetPurgeable(REF, newState, oldState);
}

/* Archived as its memory object: only something that sends ports (XPC) can carry it. */
- (void)encodeWithCoder:(NSCoder *)coder
{
    if ([coder respondsToSelector:@selector(encodeXPCObject:forKey:)])
        [(id)coder encodeXPCObject:IOSurfaceCreateXPCObject(REF) forKey:@"xpcObject"];
}

- (instancetype)initWithCoder:(NSCoder *)coder
{
    if (![coder respondsToSelector:@selector(decodeXPCObjectOfType:forKey:)])
        return nil;
    xpc_object_t x = [(id)coder decodeXPCObjectOfType:XPC_TYPE_MACH_SEND forKey:@"xpcObject"];
    return x ? (__bridge_transfer IOSurface *)IOSurfaceLookupFromXPCObject(x) : nil;
}

- (NSString *)description
{
    return [NSString stringWithFormat:@"<IOSurface: %p>\n    id =  0x%08x \n    width =  %zu \n    height =  %zu \n    pixelFormat =     %x \n    name =  %@",
                                      self, _id, (size_t)_what.width, (size_t)_what.height, _what.pixelFormat,
                                      (__bridge_transfer NSString *)IOSurfaceCopyValue(REF, kIOSurfaceName) ?: [NSProcessInfo processInfo].processName];
}

@end

/* --- shared events: signalled values across processes (GPU work); with no GPU, a value
   that's set and read here --- */

@interface IOSurfaceSharedEvent : NSObject <NSSecureCoding>
@end

@implementation IOSurfaceSharedEvent {
    _Atomic uint64_t _value;
}
+ (BOOL)supportsSecureCoding { return YES; }
- (uint64_t)signaledValue { return atomic_load(&_value); }
- (void)setSignaledValue:(uint64_t)v { atomic_store(&_value, v); }
- (void)encodeWithCoder:(NSCoder *)coder { [coder encodeInt64:(int64_t)self.signaledValue forKey:@"signaledValue"]; }
- (instancetype)initWithCoder:(NSCoder *)coder
{
    if ((self = [super init]))
        atomic_store(&_value, (uint64_t)[coder decodeInt64ForKey:@"signaledValue"]);
    return self;
}
@end

@interface IOSurfaceSharedEventListener : NSObject
@end
@implementation IOSurfaceSharedEventListener
- (instancetype)initWithDispatchQueue:(dispatch_queue_t)queue { return [super init]; }
@end

/* --- private calls apps make (argument layouts as Apple's). Finch's surfaces are plain
   memory: not tiled, not compressed, not protected, with no accelerator bound. --- */

kern_return_t IOSurfaceLockPlane(IOSurfaceRef buffer, size_t plane, IOSurfaceLockOptions options, uint32_t *seed) { return IOSurfaceLock(buffer, options, seed); }
kern_return_t IOSurfaceUnlockPlane(IOSurfaceRef buffer, size_t plane, IOSurfaceLockOptions options, uint32_t *seed) { return IOSurfaceUnlock(buffer, options, seed); }

void
IOSurfaceGetExtendedPixelsOfPlane(IOSurfaceRef buffer, size_t plane, size_t *left, size_t *right, size_t *top, size_t *bottom)
{
    if (left) *left = 0;
    if (right) *right = 0;
    if (top) *top = 0;
    if (bottom) *bottom = 0;
}

Boolean IOSurfaceIsTiled(IOSurfaceRef buffer) { return false; }
uint32_t IOSurfaceGetCompressionTypeOfPlane(IOSurfaceRef buffer, size_t plane) { return 0; }
size_t IOSurfaceGetCompressedTileWidthOfPlane(IOSurfaceRef buffer, size_t plane) { return 0; }
size_t IOSurfaceGetCompressedTileHeightOfPlane(IOSurfaceRef buffer, size_t plane) { return 0; }
size_t IOSurfaceGetWidthInCompressedTilesOfPlane(IOSurfaceRef buffer, size_t plane) { return 0; }
size_t IOSurfaceGetHeightInCompressedTilesOfPlane(IOSurfaceRef buffer, size_t plane) { return 0; }
size_t IOSurfaceGetBytesPerRowOfTileDataOfPlane(IOSurfaceRef buffer, size_t plane) { return 0; }
size_t IOSurfaceGetBytesPerRowOfCompressedTileHeaderGroupsOfPlane(IOSurfaceRef buffer, size_t plane) { return 0; }
void *IOSurfaceGetBaseAddressOfCompressedTileDataRegionOfPlane(IOSurfaceRef buffer, size_t plane) { return NULL; }
void *IOSurfaceGetBaseAddressOfCompressedTileHeaderRegionOfPlane(IOSurfaceRef buffer, size_t plane) { return NULL; }
uint32_t IOSurfaceGetHTPCVerticalHeaderGroupingModeOfPlane(IOSurfaceRef buffer, size_t plane) { return 0; }
int32_t IOSurfaceGetProhibitUseCount(IOSurfaceRef buffer) { return 0; }
uint64_t IOSurfaceGetProtectionOptions(IOSurfaceRef buffer) { return 0; }
Boolean IOSurfaceSupportsProtectionOptions(IOSurfaceRef buffer, uint64_t options) { return options == 0; }
kern_return_t IOSurfaceBindAccel(IOSurfaceRef buffer, uint32_t accel) { return KERN_SUCCESS; }

/* The YCbCr matrix, kept with the surface's attachments. */
kern_return_t
IOSurfaceGetYCbCrMatrix(IOSurfaceRef buffer, uint32_t *matrix)
{
    if (!buffer)
        return (kern_return_t)0xe00002c2;
    NSNumber *m = (__bridge_transfer NSNumber *)IOSurfaceCopyValue(buffer, CFSTR("IOSurfaceYCbCrMatrix"));
    if (matrix)
        *matrix = m.unsignedIntValue;
    return KERN_SUCCESS;
}

kern_return_t
IOSurfaceSetYCbCrMatrix(IOSurfaceRef buffer, uint32_t matrix)
{
    if (!buffer)
        return (kern_return_t)0xe00002c2;
    IOSurfaceSetValue(buffer, CFSTR("IOSurfaceYCbCrMatrix"), (__bridge CFTypeRef) @(matrix));
    return KERN_SUCCESS;
}

/* Data properties and bulk attachments go to the kernel's surface: there's none to hold
   them. */
kern_return_t IOSurfaceSetDataProperty(IOSurfaceRef buffer, CFStringRef key, const void *data, size_t size) { return (kern_return_t)0xe00002c7; }
kern_return_t IOSurfaceGetDataProperty(IOSurfaceRef buffer, CFStringRef key, void *data, size_t *size) { return (kern_return_t)0xe00002c7; }
kern_return_t IOSurfaceGetBulkAttachments(IOSurfaceRef buffer, void *attachments) { return (kern_return_t)0xe00002bc; }
kern_return_t IOSurfaceSetBulkAttachments2(IOSurfaceRef buffer, const void *attachments, uint32_t which) { return KERN_SUCCESS; }

/* Child surfaces, wrapped client images: not made here. */
IOSurfaceRef IOSurfaceCreateChildSurface(IOSurfaceRef parent, CFDictionaryRef properties) { return NULL; }
IOSurfaceRef IOSurfaceWrapClientImage(void *a, void *b, void *c, void *d, void *e, void *f) { return NULL; }

/* Wiring keeps the memory resident; it always is. */
id
IOSurfaceCreateWiringAssertion(IOSurfaceRef buffer)
{
    return [[NSObject alloc] init];
}

/* Notifiers tell of surfaces' events from the kernel: there are none. */
typedef struct __IOSurfaceNotifier *IOSurfaceNotifierRef;
kern_return_t
IOSurfaceNotifierCreate(IOSurfaceNotifierRef *notifier, void *callback, void *refcon)
{
    if (notifier)
        *notifier = NULL;
    return (kern_return_t)0xe00002c7;
}
void IOSurfaceNotifierSetDispatchQueue(IOSurfaceNotifierRef notifier, dispatch_queue_t queue) {}
