/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * FSEvents (FSEvents.h): streams of what changes in the file system, from finch-fseventsd (userland/fseventsd), which
 * does the joining, the waiting and the remembering. A stream has a port of its own that the service sends to. A thread
 * of dispatch's takes messages in; they reach the callback on the stream's run loops or its queue, and only then may the
 * service send more. If the service goes away, the stream asks its successor for what happened since.
 */
#include "../CarbonCore/CarbonCore_Finch.h"
#include <dispatch/dispatch.h>
#include <errno.h>
#include <fcntl.h>
#include <mach/mach.h>
#include <pthread.h>
#include <servers/bootstrap.h>
#include <stdatomic.h>
#include <sys/mount.h>
#include <sys/param.h>
#include <sys/stat.h>
#include <unistd.h>
#include <xpc/xpc.h>

#include "../../fseventsd/fseventsd.h"

typedef struct _xpc_pipe_s *xpc_pipe_t;
xpc_pipe_t xpc_pipe_create_from_port(mach_port_t port, uint64_t flags);
int xpc_pipe_simpleroutine(xpc_pipe_t pipe, xpc_object_t message);
int xpc_pipe_routine(xpc_pipe_t pipe, xpc_object_t message, xpc_object_t *reply);
void xpc_dictionary_set_mach_send(xpc_object_t dictionary, const char *key, mach_port_t port);

struct part { /* a message's events, until they are given to the callback */
    struct part *next;
    size_t size;
    char data[];
};

struct __FSEventStream {
    _Atomic int refcount;
    FSEventStreamCallback callback;
    FSEventStreamContext context;
    CFAllocatorRef allocator;
    CFArrayRef paths, exclusions;
    FSEventStreamEventId since, latest;
    CFTimeInterval latency;
    FSEventStreamCreateFlags flags;
    dev_t device;
    char mount[MAXPATHLEN]; /* of the device; its paths are told without this */
    CFRunLoopSourceRef source;
    CFMutableArrayRef loops; /* run loop, mode, over and over */
    dispatch_queue_t queue;
    bool started, invalid;

    /* under `lock` */
    pthread_mutex_t lock;
    pthread_cond_t came;
    struct part *first, **last;
    uint64_t number, messages; /* of the stream at the service, and of its last message */
    FSEventStreamEventId begun;
    bool owes;                 /* a message was taken in, and the service isn't told yet */
    FSEventStreamEventId taken; /* the last that came */
    dispatch_source_t receiver;
    unsigned generation;
};

#pragma mark - The service

static xpc_pipe_t
service(bool again)
{
    static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
    static xpc_pipe_t pipe;
    pthread_mutex_lock(&lock);
    if (again && pipe) {
        xpc_release(pipe);
        pipe = NULL;
    }
    if (!pipe) {
        /* (outside Finch that name is macOS's own service, which speaks otherwise) */
        const char *name = getenv(FSD_ENV);
        if (!name && access(FSD_MARK, F_OK) == 0)
            name = FSD_SERVICE;
        mach_port_t port = MACH_PORT_NULL;
        if (name && bootstrap_look_up(bootstrap_port, name, &port) == KERN_SUCCESS)
            pipe = xpc_pipe_create_from_port(port, 0);
    }
    xpc_pipe_t p = pipe ? (xpc_pipe_t)xpc_retain(pipe) : NULL;
    pthread_mutex_unlock(&lock);
    return p;
}

static xpc_object_t
request(const char *op)
{
    xpc_object_t m = xpc_dictionary_create(NULL, NULL, 0);
    xpc_dictionary_set_string(m, FSD_OP, op);
    return m;
}

/* The service's reply, or NULL if it isn't there or says no. Takes the message over. */
static xpc_object_t
ask(xpc_object_t m)
{
    xpc_object_t reply = NULL;
    for (int again = 0; again < 2 && !reply; again++) {
        xpc_pipe_t p = service(again);
        if (!p)
            continue;
        if (xpc_pipe_routine(p, m, &reply))
            reply = NULL;
        xpc_release(p);
    }
    xpc_release(m);
    if (reply && (xpc_get_type(reply) != XPC_TYPE_DICTIONARY || xpc_dictionary_get_int64(reply, FSD_ERROR))) {
        xpc_release(reply);
        reply = NULL;
    }
    return reply;
}

static void
say(xpc_object_t m) /* without a reply */
{
    xpc_pipe_t p = service(false);
    if (p) {
        xpc_pipe_simpleroutine(p, m);
        xpc_release(p);
    }
    xpc_release(m);
}

#pragma mark - Creating

/* A path by its real name, as the kernel tells of it; where there's nothing yet, what is there and the rest. */
static void
real_name(const char *path, char out[MAXPATHLEN])
{
    char part[MAXPATHLEN], rest[MAXPATHLEN] = "";
    strlcpy(part, path, sizeof part);
    size_t n = strlen(part);
    while (n > 1 && part[n - 1] == '/')
        part[--n] = 0;
    for (;;) {
        int fd = open(part, O_EVTONLY | O_CLOEXEC | O_NONBLOCK);
        bool ok = fd >= 0 && fcntl(fd, F_GETPATH, out) == 0;
        if (fd >= 0)
            close(fd);
        else if (errno == EACCES || errno == EPERM)
            ok = realpath(part, out) != NULL;
        if (ok) {
            if (*rest && strcmp(out, "/"))
                strlcat(out, "/", MAXPATHLEN);
            strlcat(out, rest, MAXPATHLEN);
            return;
        }
        char *slash = strrchr(part, '/');
        if (!slash || !strcmp(part, "/")) {
            strlcpy(out, path, MAXPATHLEN);
            return;
        }
        char longer[MAXPATHLEN];
        snprintf(longer, sizeof longer, "%s%s%s", slash + 1, *rest ? "/" : "", rest);
        strlcpy(rest, longer, sizeof rest);
        slash[slash == part] = 0;
    }
}

static void drain(FSEventStreamRef s);

static void
perform(void *info)
{
    drain(info);
}

static FSEventStreamRef
create(CFAllocatorRef allocator, FSEventStreamCallback callback, FSEventStreamContext *context, CFArrayRef paths, FSEventStreamEventId since,
       CFTimeInterval latency, FSEventStreamCreateFlags flags, dev_t device)
{
    if (!callback || !paths || CFArrayGetCount(paths) == 0)
        return NULL;
    if (flags & (kFSEventStreamCreateFlagUseExtendedData | kFSEventStreamCreateWithDocID) && !(flags & kFSEventStreamCreateFlagUseCFTypes)) {
        fprintf(stderr, "FSEventStreamCreate: extended data needs kFSEventStreamCreateFlagUseCFTypes\n");
        return NULL;
    }
    FSEventStreamRef s = calloc(1, sizeof *s);
    s->refcount = 1;
    s->callback = callback;
    if (context) {
        s->context = *context;
        if (context->retain && context->info)
            s->context.info = (void *)context->retain(context->info);
    }
    s->allocator = allocator ? (CFAllocatorRef)CFRetain(allocator) : NULL;
    s->paths = CFArrayCreateCopy(allocator, paths);
    s->since = s->latest = since;
    s->latency = latency;
    s->flags = flags;
    s->device = device;
    s->loops = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
    s->last = &s->first;
    pthread_mutex_init(&s->lock, NULL);
    pthread_cond_init(&s->came, NULL);
    return s;
}

FSEventStreamRef
FSEventStreamCreate(CFAllocatorRef allocator, FSEventStreamCallback callback, FSEventStreamContext *context, CFArrayRef pathsToWatch,
                    FSEventStreamEventId sinceWhen, CFTimeInterval latency, FSEventStreamCreateFlags flags)
{
    return create(allocator, callback, context, pathsToWatch, sinceWhen, latency, flags, 0);
}

FSEventStreamRef
FSEventStreamCreateRelativeToDevice(CFAllocatorRef allocator, FSEventStreamCallback callback, FSEventStreamContext *context, dev_t deviceToWatch,
                                    CFArrayRef pathsToWatchRelativeToDevice, FSEventStreamEventId sinceWhen, CFTimeInterval latency, FSEventStreamCreateFlags flags)
{
    return create(allocator, callback, context, pathsToWatchRelativeToDevice, sinceWhen, latency, flags, deviceToWatch);
}

void
FSEventStreamRetain(FSEventStreamRef s)
{
    if (s)
        atomic_fetch_add(&s->refcount, 1);
}

static void
free_parts(FSEventStreamRef s)
{
    for (struct part *p = s->first, *n; p; p = n) {
        n = p->next;
        free(p);
    }
    s->first = NULL;
    s->last = &s->first;
}

void
FSEventStreamRelease(FSEventStreamRef s)
{
    if (!s || atomic_fetch_sub(&s->refcount, 1) != 1)
        return;
    if (s->started || s->source || s->queue)
        FSEventStreamInvalidate(s);
    if (s->context.release && s->context.info)
        s->context.release(s->context.info);
    CFRelease(s->paths);
    CFRelease(s->loops);
    if (s->exclusions)
        CFRelease(s->exclusions);
    if (s->allocator)
        CFRelease(s->allocator);
    free_parts(s);
    pthread_mutex_destroy(&s->lock);
    pthread_cond_destroy(&s->came);
    free(s);
}

#pragma mark - Where the callback is called

void
FSEventStreamScheduleWithRunLoop(FSEventStreamRef s, CFRunLoopRef runLoop, CFStringRef runLoopMode)
{
    if (!s || !runLoop || !runLoopMode || s->invalid || s->queue)
        return;
    if (!s->source) {
        CFRunLoopSourceContext c = {.info = s, .perform = perform};
        s->source = CFRunLoopSourceCreate(NULL, 0, &c);
    }
    CFArrayAppendValue(s->loops, runLoop);
    CFArrayAppendValue(s->loops, runLoopMode);
    CFRunLoopAddSource(runLoop, s->source, runLoopMode);
}

void
FSEventStreamUnscheduleFromRunLoop(FSEventStreamRef s, CFRunLoopRef runLoop, CFStringRef runLoopMode)
{
    if (!s || !runLoop || !runLoopMode)
        return;
    for (CFIndex i = 0; i + 1 < CFArrayGetCount(s->loops); i += 2)
        if (CFArrayGetValueAtIndex(s->loops, i) == runLoop && CFEqual(CFArrayGetValueAtIndex(s->loops, i + 1), runLoopMode)) {
            CFRunLoopRemoveSource(runLoop, s->source, runLoopMode);
            CFArrayRemoveValueAtIndex(s->loops, i);
            CFArrayRemoveValueAtIndex(s->loops, i);
            return;
        }
}

void
FSEventStreamSetDispatchQueue(FSEventStreamRef s, dispatch_queue_t q)
{
    if (!s || s->invalid)
        return;
    if (q)
        dispatch_retain(q);
    if (s->queue)
        dispatch_release(s->queue);
    s->queue = q;
}

static void
wake(FSEventStreamRef s)
{
    if (s->queue) {
        FSEventStreamRetain(s);
        dispatch_async(s->queue, ^{
            drain(s);
            FSEventStreamRelease(s);
        });
        return;
    }
    if (!s->source)
        return;
    CFRunLoopSourceSignal(s->source);
    for (CFIndex i = 0; i + 1 < CFArrayGetCount(s->loops); i += 2)
        CFRunLoopWakeUp((CFRunLoopRef)CFArrayGetValueAtIndex(s->loops, i));
}

/* A path as the stream's client knows it. */
static const char *
as_asked(FSEventStreamRef s, const char *path)
{
    if (!s->device)
        return path;
    size_t n = strlen(s->mount);
    if (n > 1 && !strncmp(path, s->mount, n) && (path[n] == '/' || !path[n]))
        path += n;
    return *path == '/' ? path + 1 : path;
}

static void
deliver(FSEventStreamRef s, const struct part *part)
{
    size_t n = 0;
    struct fsd_event r;
    for (const char *p = part->data, *end = p + part->size; end - p > (ptrdiff_t)sizeof r; p += sizeof r + r.length) {
        memcpy(&r, p, sizeof r);
        if (r.length > (size_t)(end - p) - sizeof r)
            break;
        n++;
    }
    if (!n)
        return;
    const void **paths = calloc(n, sizeof *paths);
    FSEventStreamEventFlags *flags = calloc(n, sizeof *flags);
    FSEventStreamEventId *ids = calloc(n, sizeof *ids);
    bool cf = s->flags & kFSEventStreamCreateFlagUseCFTypes, more = s->flags & (kFSEventStreamCreateFlagUseExtendedData | kFSEventStreamCreateWithDocID);
    const char *p = part->data;
    for (size_t i = 0; i < n; i++, p += sizeof r + r.length) {
        memcpy(&r, p, sizeof r);
        const char *path = p + sizeof r;
        path = r.flags & (kFSEventStreamEventFlagHistoryDone | kFSEventStreamEventFlagRootChanged) ? path : as_asked(s, path);
        flags[i] = r.flags;
        ids[i] = r.id;
        if (r.id > s->latest || s->latest == kFSEventStreamEventIdSinceNow)
            s->latest = r.id ?: s->latest;
        if (!cf) {
            paths[i] = path;
            continue;
        }
        CFStringRef name = CFStringCreateWithFileSystemRepresentation(NULL, path) ?: CFStringCreateWithCString(NULL, path, kCFStringEncodingISOLatin1);
        paths[i] = name;
        if (more) {
            CFMutableDictionaryRef d = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
            CFDictionarySetValue(d, kFSEventStreamEventExtendedDataPathKey, name);
            CFNumberRef file = CFNumberCreate(NULL, kCFNumberSInt64Type, &r.file), doc = CFNumberCreate(NULL, kCFNumberSInt32Type, &r.docid);
            if (r.file)
                CFDictionarySetValue(d, kFSEventStreamEventExtendedFileIDKey, file);
            if (r.docid && s->flags & kFSEventStreamCreateWithDocID)
                CFDictionarySetValue(d, kFSEventStreamEventExtendedDocIDKey, doc);
            CFRelease(file);
            CFRelease(doc);
            CFRelease(name);
            paths[i] = d;
        }
    }
    CFArrayRef list = cf ? CFArrayCreate(NULL, paths, (CFIndex)n, &kCFTypeArrayCallBacks) : NULL;
    s->callback(s, s->context.info, n, cf ? (void *)list : (void *)paths, flags, ids);
    if (cf) {
        for (size_t i = 0; i < n; i++)
            CFRelease(paths[i]);
        CFRelease(list);
    }
    free(paths);
    free(flags);
    free(ids);
}

static void
drain(FSEventStreamRef s)
{
    FSEventStreamRetain(s);
    for (;;) {
        pthread_mutex_lock(&s->lock);
        struct part *p = s->started ? s->first : NULL;
        if (p && !(s->first = p->next))
            s->last = &s->first;
        bool done = !p && s->owes;
        if (done)
            s->owes = false;
        uint64_t number = s->number;
        pthread_mutex_unlock(&s->lock);
        if (p) {
            deliver(s, p);
            free(p);
            continue;
        }
        if (done) {
            xpc_object_t m = request(FSD_ACK);
            xpc_dictionary_set_uint64(m, FSD_STREAM, number);
            say(m);
        }
        break;
    }
    FSEventStreamRelease(s);
}

#pragma mark - Starting and stopping

static void
take_in(FSEventStreamRef s, const void *data, size_t n) /* with the lock */
{
    if (!data || !n)
        return;
    struct part *p = malloc(sizeof *p + n);
    p->next = NULL;
    p->size = n;
    memcpy(p->data, data, n);
    struct fsd_event r;
    for (const char *q = p->data, *end = q + n; end - q > (ptrdiff_t)sizeof r; q += sizeof r + r.length) {
        memcpy(&r, q, sizeof r);
        if (r.length > (size_t)(end - q) - sizeof r)
            break;
        if (r.id > s->taken)
            s->taken = r.id;
    }
    *s->last = p;
    s->last = &p->next;
}

static bool begin(FSEventStreamRef s, FSEventStreamEventId since, unsigned after);
static void again(FSEventStreamRef s, unsigned generation, FSEventStreamEventId since, int times);

/* The service has gone: the next one has what happened meanwhile, or says that it doesn't know. */
static void
lost(FSEventStreamRef s, unsigned generation)
{
    pthread_mutex_lock(&s->lock);
    bool still = s->started && s->generation == generation;
    FSEventStreamEventId since = s->taken > s->begun ? s->taken : s->begun;
    dispatch_source_t old = still ? s->receiver : NULL;
    if (still)
        s->receiver = NULL;
    pthread_mutex_unlock(&s->lock);
    if (!old)
        return;
    dispatch_source_cancel(old);
    dispatch_release(old);
    FSEventStreamRetain(s);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ again(s, generation, since, 0); });
}

static void
again(FSEventStreamRef s, unsigned generation, FSEventStreamEventId since, int times)
{
    pthread_mutex_lock(&s->lock);
    bool wanted = s->started && s->generation == generation;
    pthread_mutex_unlock(&s->lock);
    if (wanted && !begin(s, since, generation) && times < 120) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 500 * NSEC_PER_MSEC), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ again(s, generation, since, times + 1); });
        return;
    }
    FSEventStreamRelease(s);
}

/* Something came to a stream's port. */
static void
receive(FSEventStreamRef s, mach_port_t port, unsigned generation)
{
    struct {
        struct fsd_message m;
        mach_msg_max_trailer_t trailer;
    } in;
    while (mach_msg(&in.m.header, MACH_RCV_MSG | MACH_RCV_TIMEOUT, 0, sizeof in, port, 0, MACH_PORT_NULL) == MACH_MSG_SUCCESS) {
        if (in.m.header.msgh_id == MACH_NOTIFY_NO_SENDERS) {
            lost(s, generation);
            return;
        }
        if (in.m.header.msgh_id != FSD_MESSAGE || in.m.header.msgh_size != sizeof in.m || !(in.m.header.msgh_bits & MACH_MSGH_BITS_COMPLEX) ||
            in.m.data.type != MACH_MSG_OOL_DESCRIPTOR) {
            mach_msg_destroy(&in.m.header);
            continue;
        }
        pthread_mutex_lock(&s->lock);
        bool ours = s->started && s->generation == generation;
        if (ours) {
            take_in(s, in.m.data.address, in.m.data.size);
            s->messages = in.m.number;
            s->owes = true;
            pthread_cond_broadcast(&s->came);
        }
        pthread_mutex_unlock(&s->lock);
        mach_msg_destroy(&in.m.header);
        if (ours)
            wake(s);
    }
}

/* `after`: the start that this takes the place of, unless the stream was stopped meanwhile; 0: a new one. */
static bool
begin(FSEventStreamRef s, FSEventStreamEventId since, unsigned after)
{
    xpc_object_t m = request(FSD_START), paths = xpc_array_create(NULL, 0), given = xpc_array_create(NULL, 0), except = xpc_array_create(NULL, 0);
    char path[MAXPATHLEN], whole[MAXPATHLEN], real[MAXPATHLEN];
    if (s->device) {
        struct statfs *all;
        int n = getmntinfo_r_np(&all, MNT_NOWAIT);
        for (int i = 0; i < n; i++)
            if (all[i].f_fsid.val[0] == s->device)
                strlcpy(s->mount, all[i].f_mntonname, sizeof s->mount);
        if (n > 0)
            free(all);
    }
    for (int k = 0; k < 2; k++) {
        CFArrayRef list = k ? s->exclusions : s->paths;
        for (CFIndex i = 0; list && i < CFArrayGetCount(list); i++) {
            CFStringRef one = CFArrayGetValueAtIndex(list, i);
            if (CFGetTypeID(one) != CFStringGetTypeID() || !CFStringGetFileSystemRepresentation(one, path, sizeof path))
                continue;
            if (s->device) {
                snprintf(whole, sizeof whole, "%s/%s", strcmp(s->mount, "/") ? s->mount : "", path[0] == '/' ? path + 1 : path);
            } else if (path[0] != '/') {
                char here[MAXPATHLEN];
                snprintf(whole, sizeof whole, "%s/%s", getcwd(here, sizeof here) ?: "", path);
            } else {
                strlcpy(whole, path, sizeof whole);
            }
            real_name(whole, real);
            xpc_array_set_string(k ? except : paths, XPC_ARRAY_APPEND, real);
            if (!k)
                xpc_array_set_string(given, XPC_ARRAY_APPEND, path);
        }
    }
    mach_port_t port = MACH_PORT_NULL;
    mach_port_options_t options = {.flags = MPO_INSERT_SEND_RIGHT | MPO_QLIMIT, .mpl = {MACH_PORT_QLIMIT_DEFAULT}};
    if (mach_port_construct(mach_task_self(), &options, 0, &port)) {
        xpc_release(m);
        xpc_release(paths);
        xpc_release(given);
        xpc_release(except);
        return false;
    }
    xpc_dictionary_set_mach_send(m, FSD_PORT, port);
    xpc_dictionary_set_value(m, FSD_PATHS, paths);
    xpc_dictionary_set_value(m, FSD_GIVEN, given);
    xpc_dictionary_set_value(m, FSD_EXCEPT, except);
    xpc_dictionary_set_uint64(m, FSD_SINCE, since);
    xpc_dictionary_set_double(m, FSD_LATENCY, s->latency);
    xpc_dictionary_set_uint64(m, FSD_FLAGS, s->flags);
    xpc_dictionary_set_int64(m, FSD_DEVICE, s->device);
    xpc_release(paths);
    xpc_release(given);
    xpc_release(except);

    /* (before it's asked for: what is there already comes at once) */
    pthread_mutex_lock(&s->lock);
    if (after && (!s->started || s->generation != after)) {
        pthread_mutex_unlock(&s->lock);
        mach_port_deallocate(mach_task_self(), port);
        mach_port_mod_refs(mach_task_self(), port, MACH_PORT_RIGHT_RECEIVE, -1);
        xpc_release(m);
        return true;
    }
    unsigned generation = after ?: ++s->generation;
    s->messages = 0;
    s->owes = false;
    s->number = 0;
    s->started = true;
    pthread_mutex_unlock(&s->lock);
    xpc_object_t reply = ask(m);
    mach_port_deallocate(mach_task_self(), port); /* (only the service has a right to send now) */
    if (!reply) {
        mach_port_mod_refs(mach_task_self(), port, MACH_PORT_RIGHT_RECEIVE, -1);
        return false;
    }
    dispatch_source_t receiver = dispatch_source_create(DISPATCH_SOURCE_TYPE_MACH_RECV, port, 0, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
    FSEventStreamRetain(s);
    dispatch_source_set_event_handler(receiver, ^{ receive(s, port, generation); });
    dispatch_source_set_cancel_handler(receiver, ^{
        mach_port_mod_refs(mach_task_self(), port, MACH_PORT_RIGHT_RECEIVE, -1);
        FSEventStreamRelease(s);
    });
    mach_port_t before = MACH_PORT_NULL;
    mach_port_request_notification(mach_task_self(), port, MACH_NOTIFY_NO_SENDERS, 0, port, MACH_MSG_TYPE_MAKE_SEND_ONCE, &before);
    pthread_mutex_lock(&s->lock);
    if (!s->started || s->generation != generation) { /* stopped meanwhile */
        pthread_mutex_unlock(&s->lock);
        xpc_object_t stop = request(FSD_STOP);
        xpc_dictionary_set_uint64(stop, FSD_STREAM, xpc_dictionary_get_uint64(reply, FSD_STREAM));
        say(stop);
        xpc_release(reply);
        dispatch_resume(receiver);
        dispatch_source_cancel(receiver);
        dispatch_release(receiver);
        return true;
    }
    s->number = xpc_dictionary_get_uint64(reply, FSD_STREAM);
    s->begun = since == kFSEventStreamEventIdSinceNow ? xpc_dictionary_get_uint64(reply, FSD_ID) : since;
    s->receiver = receiver;
    pthread_mutex_unlock(&s->lock);
    xpc_release(reply);
    dispatch_resume(receiver);
    return true;
}

Boolean
FSEventStreamStart(FSEventStreamRef s)
{
    if (!s || s->started || s->invalid || (!s->queue && !CFArrayGetCount(s->loops)))
        return false;
    /* (one that was stopped goes on from there) */
    FSEventStreamEventId since = s->latest != kFSEventStreamEventIdSinceNow ? s->latest : s->begun ? s->begun : s->since;
    if (begin(s, since, 0))
        return true;
    s->started = false;
    return false;
}

void
FSEventStreamStop(FSEventStreamRef s)
{
    if (!s || !s->started)
        return;
    pthread_mutex_lock(&s->lock);
    s->started = false;
    s->generation++;
    dispatch_source_t receiver = s->receiver;
    s->receiver = NULL;
    uint64_t number = s->number;
    free_parts(s); /* (after a new start they are asked for again) */
    pthread_cond_broadcast(&s->came);
    pthread_mutex_unlock(&s->lock);
    xpc_object_t m = request(FSD_STOP);
    xpc_dictionary_set_uint64(m, FSD_STREAM, number);
    say(m);
    if (receiver) {
        dispatch_source_cancel(receiver);
        dispatch_release(receiver);
    }
}

void
FSEventStreamInvalidate(FSEventStreamRef s)
{
    if (!s || s->invalid)
        return;
    FSEventStreamStop(s);
    s->invalid = true;
    if (s->source) {
        CFRunLoopSourceInvalidate(s->source);
        CFRelease(s->source);
        s->source = NULL;
    }
    CFArrayRemoveAllValues(s->loops);
    if (s->queue) {
        dispatch_release(s->queue);
        s->queue = NULL;
    }
}

#pragma mark - Flushing

FSEventStreamEventId
FSEventStreamFlushAsync(FSEventStreamRef s)
{
    if (!s || !s->started)
        return 0;
    xpc_object_t m = request(FSD_FLUSH);
    xpc_dictionary_set_uint64(m, FSD_STREAM, s->number);
    xpc_object_t reply = ask(m);
    FSEventStreamEventId id = reply ? xpc_dictionary_get_uint64(reply, FSD_ID) : 0;
    if (reply)
        xpc_release(reply);
    return id ?: s->latest != kFSEventStreamEventIdSinceNow ? s->latest : 0;
}

void
FSEventStreamFlushSync(FSEventStreamRef s)
{
    if (!s || !s->started)
        return;
    xpc_object_t m = request(FSD_FLUSH);
    xpc_dictionary_set_uint64(m, FSD_STREAM, s->number);
    xpc_dictionary_set_bool(m, FSD_SYNC, true);
    xpc_object_t reply = ask(m);
    if (!reply)
        return;
    size_t n = 0;
    const void *data = xpc_dictionary_get_data(reply, FSD_DATA, &n);
    struct timespec until;
    clock_gettime(CLOCK_REALTIME, &until);
    until.tv_sec += 2;
    pthread_mutex_lock(&s->lock);
    while (s->started && s->messages < xpc_dictionary_get_uint64(reply, FSD_NUMBER) && !pthread_cond_timedwait(&s->came, &s->lock, &until))
        ;
    if (s->started)
        take_in(s, data, n);
    pthread_mutex_unlock(&s->lock);
    xpc_release(reply);
    drain(s);
}

#pragma mark - What a stream is

FSEventStreamEventId FSEventStreamGetLatestEventId(ConstFSEventStreamRef s) { return s ? s->latest : 0; }
dev_t FSEventStreamGetDeviceBeingWatched(ConstFSEventStreamRef s) { return s ? s->device : 0; }

CF_RETURNS_RETAINED CFArrayRef
FSEventStreamCopyPathsBeingWatched(ConstFSEventStreamRef s)
{
    return s ? CFArrayCreateCopy(NULL, s->paths) : NULL;
}

Boolean
FSEventStreamSetExclusionPaths(FSEventStreamRef s, CFArrayRef pathsToExclude)
{
    if (!s || !pathsToExclude || CFArrayGetCount(pathsToExclude) > 8)
        return false;
    if (s->exclusions)
        CFRelease(s->exclusions);
    s->exclusions = CFArrayCreateCopy(NULL, pathsToExclude);
    return true;
}

CF_RETURNS_RETAINED CFStringRef
FSEventStreamCopyDescription(ConstFSEventStreamRef s)
{
    if (!s)
        return CFSTR("");
    CFMutableStringRef d = CFStringCreateMutable(NULL, 0);
    CFIndex n = CFArrayGetCount(s->paths);
    CFStringAppendFormat(d, NULL, CFSTR("FSEventStreamRef @ %p:\n   allocator = %p\n   callback = %p\n   context = {%ld, %p, %p, %p, %p}\n   numPathsToWatch = %ld\n   pathsToWatch = %p\n"),
                         s, s->allocator, s->callback, s->context.version, s->context.info, s->context.retain, s->context.release, s->context.copyDescription, n, s->paths);
    for (CFIndex i = 0; i < n; i++)
        CFStringAppendFormat(d, NULL, CFSTR("        pathsToWatch[%ld] = '%@'\n"), i, CFArrayGetValueAtIndex(s->paths, i));
    CFStringAppendFormat(d, NULL, CFSTR("   latestEventId = %lld\n   latency = %llu (microseconds)\n   flags = 0x%08x\n"), (long long)s->latest,
                         (unsigned long long)(s->latency * 1e6), (unsigned)s->flags);
    return d;
}

void
FSEventStreamShow(ConstFSEventStreamRef s)
{
    CFStringRef d = FSEventStreamCopyDescription(s);
    if (d) {
        CFShow(d);
        CFRelease(d);
    }
}

#pragma mark - Numbers and volumes

FSEventStreamEventId
FSEventsGetCurrentEventId(void)
{
    xpc_object_t reply = ask(request(FSD_CURRENT));
    FSEventStreamEventId id = reply ? xpc_dictionary_get_uint64(reply, FSD_ID) : 0;
    if (reply)
        xpc_release(reply);
    return id;
}

FSEventStreamEventId
FSEventsGetLastEventIdForDeviceBeforeTime(dev_t dev, CFAbsoluteTime time)
{
    xpc_object_t m = request(FSD_BEFORE);
    xpc_dictionary_set_int64(m, FSD_DEVICE, dev);
    xpc_dictionary_set_int64(m, FSD_TIME, (int64_t)(time + kCFAbsoluteTimeIntervalSince1970));
    xpc_object_t reply = ask(m);
    FSEventStreamEventId id = reply ? xpc_dictionary_get_uint64(reply, FSD_ID) : 0;
    if (reply)
        xpc_release(reply);
    return id;
}

CF_RETURNS_RETAINED CFUUIDRef
FSEventsCopyUUIDForDevice(dev_t dev)
{
    xpc_object_t m = request(FSD_UUID);
    xpc_dictionary_set_int64(m, FSD_DEVICE, dev);
    xpc_object_t reply = ask(m);
    const uint8_t *u = reply ? xpc_dictionary_get_uuid(reply, FSD_UUID) : NULL;
    CFUUIDRef uuid = NULL;
    if (u) {
        CFUUIDBytes b;
        memcpy(&b, u, sizeof b);
        uuid = CFUUIDCreateFromUUIDBytes(NULL, b);
    }
    if (reply)
        xpc_release(reply);
    return uuid;
}

Boolean
FSEventsPurgeEventsForDeviceUpToEventId(dev_t dev, FSEventStreamEventId eventId)
{
    xpc_object_t m = request(FSD_PURGE);
    xpc_dictionary_set_int64(m, FSD_DEVICE, dev);
    xpc_dictionary_set_uint64(m, FSD_ID, eventId);
    xpc_object_t reply = ask(m);
    if (reply)
        xpc_release(reply);
    return reply != NULL;
}
