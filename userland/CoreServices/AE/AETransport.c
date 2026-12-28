/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Apple events between processes (AEMach.h; docs/design/CORESERVICES.md).
 *
 * Each process that handles events has a Mach port for them, registered with
 * finch-appleeventsd (userland/appleeventsd), which hands out send rights to it and is where
 * a sandboxed sender is held to its entitlements. An event goes straight from the sender to
 * that port, in one message: a header, the event flattened (AEFlatten.c) out of line, and as
 * the reply port a send-once right, to a port of the call's own when the sender waits, and to
 * the sender's registered port when the reply is to come as an event. If the receiver dies
 * or drops the message, the kernel tells the waiting sender so.
 *
 * Who sent an event is what the kernel says in the message's audit trailer. The attributes
 * that name the sender are dropped from the event and made from that.
 *
 * Received events are dispatched on the main run loop, from the first AEInstallEventHandler
 * on, unless HIToolbox takes them for its event queue, or the process reads the port itself
 * (AEGetRegisteredMachPort, AEProcessMessage).
 */
#include "AE_Finch.h"
#include <pthread.h>
#include <servers/bootstrap.h>
#include <stdatomic.h>
#include <unistd.h>
#include <xpc/xpc.h>
#include "../../appleeventsd/appleeventsd.h"

#define MESSAGE_ID 'FnAE'
#define MESSAGE_VERSION 1
#define TIMER_ID 'FnAT' /* the handler of an event needs more time (_FinchAEResetTimer) */
#define TICKS_PER_SECOND 60
#define kInternetEventClass 'GURL' /* (InternetConfig.h's) */
#define kAEGetURL 'GURL'
#define DEFAULT_SECONDS 60 /* kAEDefaultTimeout */

/* an audit token's fields (libbsm's audit_token_to_au32) */
enum { TOKEN_EUID = 1, TOKEN_EGID, TOKEN_RUID, TOKEN_RGID, TOKEN_PID };

struct message {
    mach_msg_header_t header;
    mach_msg_body_t body;
    mach_msg_ool_descriptor_t event;
    uint32_t version;
};

struct received {
    struct message m;
    mach_msg_max_trailer_t trailer;
};

#define RECEIVE_OPTIONS (MACH_RCV_MSG | MACH_RCV_TRAILER_TYPE(MACH_MSG_TRAILER_FORMAT_0) | MACH_RCV_TRAILER_ELEMENTS(MACH_RCV_TRAILER_AUDIT))

FINCH_EXPORT pid_t _FinchLSPIDForBundleIdentifier(CFStringRef bundleID);
FINCH_EXPORT pid_t _FinchLSPIDForApplicationURL(CFURLRef url);
int64_t sandbox_extension_consume(const char *token);

#pragma mark - finch-appleeventsd

/* libxpc's pipes: a request and its reply, waited for. */
typedef struct _xpc_pipe_s *xpc_pipe_t;
xpc_pipe_t xpc_pipe_create_from_port(mach_port_t port, uint64_t flags);
int xpc_pipe_routine(xpc_pipe_t pipe, xpc_object_t message, xpc_object_t *reply);
mach_port_t xpc_dictionary_copy_mach_send(xpc_object_t dictionary, const char *key);
mach_port_t xpc_dictionary_extract_mach_recv(xpc_object_t dictionary, const char *key);

/* Asks the server; its reply, or NULL if there's none to reach. */
static xpc_object_t
ask(xpc_object_t request)
{
    static xpc_pipe_t pipe;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        /* (the host tests run a server of their own) */
        const char *name = issetugid() ? NULL : getenv(APPLEEVENTSD_ENV);
        mach_port_t port = MACH_PORT_NULL;
        if (bootstrap_look_up(bootstrap_port, name ? name : APPLEEVENTSD_SERVICE, &port) || !MACH_PORT_VALID(port))
            return;
        pipe = xpc_pipe_create_from_port(port, 0);
        mach_port_deallocate(mach_task_self(), port);
    });
    xpc_object_t reply = NULL;
    if (!pipe || xpc_pipe_routine(pipe, request, &reply))
        return NULL;
    return reply;
}

static xpc_object_t
request(const char *op, pid_t pid)
{
    xpc_object_t m = xpc_dictionary_create(NULL, NULL, 0);
    xpc_dictionary_set_string(m, AED_OP, op);
    if (pid)
        xpc_dictionary_set_int64(m, AED_PID, pid);
    return m;
}

/* A send right to a process's port, by its pid or (pid 0) its bundle identifier. */
static OSStatus
look_up(pid_t pid, const char *bundle, mach_port_t *port)
{
    xpc_object_t m = request(AED_LOOK_UP, pid);
    if (bundle)
        xpc_dictionary_set_string(m, AED_BUNDLE, bundle);
    xpc_object_t reply = ask(m);
    xpc_release(m);
    *port = MACH_PORT_NULL;
    if (!reply)
        return procNotFound;
    OSStatus e = (OSStatus)xpc_dictionary_get_int64(reply, AED_ERROR);
    if (!e)
        *port = xpc_dictionary_copy_mach_send(reply, AED_PORT);
    xpc_release(reply);
    return e ? e : MACH_PORT_VALID(*port) ? noErr : procNotFound;
}

static bool launched; /* Launch Services started this process, and has sent it what to open */

/* This process's port: the one others reach, or without a server one of its own. */
static mach_port_t
registered_port(void)
{
    static mach_port_t port;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        xpc_object_t m = request(AED_CHECK_IN, 0);
        CFStringRef bundle = CFBundleGetIdentifier(CFBundleGetMainBundle());
        char buf[256];
        if (bundle && CFStringGetCString(bundle, buf, sizeof buf, kCFStringEncodingUTF8))
            xpc_dictionary_set_string(m, AED_BUNDLE, buf);
        xpc_object_t reply = ask(m);
        xpc_release(m);
        if (reply) {
            launched = xpc_dictionary_get_bool(reply, AED_LAUNCHED);
            port = xpc_dictionary_extract_mach_recv(reply, AED_PORT);
            xpc_release(reply);
        }
        if (!MACH_PORT_VALID(port)) {
            mach_port_limits_t limits = {MACH_PORT_QLIMIT_LARGE};
            mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &port);
            mach_port_set_attributes(mach_task_self(), port, MACH_PORT_LIMITS_INFO, (mach_port_info_t)&limits, MACH_PORT_LIMITS_INFO_COUNT);
        }
        mach_port_insert_right(mach_task_self(), port, port, MACH_MSG_TYPE_MAKE_SEND);
    });
    return port;
}

#pragma mark - Targets

struct target {
    bool self;
    pid_t pid;
    mach_port_t port; /* typeMachPort's */
    char bundle[256];
};

static CFStringRef
copy_string(const void *p, Size n)
{
    return CFStringCreateWithBytes(NULL, p, n, kCFStringEncodingUTF8, false);
}

/* What an address names; it may not run. */
static OSStatus
resolve(const AEAddressDesc *address, struct target *t)
{
    Size n;
    const void *p = ae_bytes(address, &n);
    *t = (struct target){0};
    switch (address->descriptorType) {
    case typeProcessSerialNumber: {
        /* {0, kCurrentProcess}, or as HIServices makes them {1, pid} */
        ProcessSerialNumber psn;
        if (n < (Size)sizeof psn)
            return paramErr;
        memcpy(&psn, p, sizeof psn);
        if (psn.highLongOfPSN == 0 && psn.lowLongOfPSN == kCurrentProcess)
            t->self = true;
        else if (psn.highLongOfPSN == 1)
            t->pid = (pid_t)psn.lowLongOfPSN;
        break;
    }
    case typeKernelProcessID:
        if (n < (Size)sizeof t->pid)
            return paramErr;
        memcpy(&t->pid, p, sizeof t->pid);
        break;
    case typeMachPort:
        if (n < (Size)sizeof t->port)
            return paramErr;
        memcpy(&t->port, p, sizeof t->port);
        return MACH_PORT_VALID(t->port) ? noErr : procNotFound;
    case typeApplicationBundleID: {
        CFStringRef bundle = copy_string(p, n), mine = CFBundleGetIdentifier(CFBundleGetMainBundle());
        if (!bundle)
            return paramErr;
        if (mine && CFStringCompare(bundle, mine, kCFCompareCaseInsensitive) == kCFCompareEqualTo)
            t->self = true;
        else if (!(t->pid = _FinchLSPIDForBundleIdentifier(bundle)))
            CFStringGetCString(bundle, t->bundle, sizeof t->bundle, kCFStringEncodingUTF8); /* the server may know it */
        CFRelease(bundle);
        break;
    }
    case typeApplicationURL: {
        CFStringRef s = copy_string(p, n);
        CFURLRef url = s ? CFURLCreateWithString(NULL, s, NULL) : NULL;
        if (s)
            CFRelease(s);
        if (!url || !CFURLResourceIsReachable(url, NULL)) {
            if (url)
                CFRelease(url);
            return paramErr;
        }
        t->pid = _FinchLSPIDForApplicationURL(url);
        CFRelease(url);
        break;
    }
    default:
        return procNotFound;
    }
    if (t->pid == getpid())
        t->self = true;
    return t->self || t->pid > 0 || *t->bundle ? noErr : procNotFound;
}

bool
ae_target_is_self(const AEAddressDesc *target)
{
    struct target t;
    return !resolve(target, &t) && t.self;
}

/* A send right to the target's port (the caller's to release), or why there's none. */
static OSStatus
port_of(const AEAddressDesc *address, mach_port_t *port)
{
    struct target t;
    OSStatus e = resolve(address, &t);
    *port = MACH_PORT_NULL;
    if (e)
        return e;
    if (t.port) {
        mach_port_type_t type = 0;
        if (mach_port_type(mach_task_self(), t.port, &type) || !(type & MACH_PORT_TYPE_SEND) ||
            mach_port_mod_refs(mach_task_self(), t.port, MACH_PORT_RIGHT_SEND, 1))
            return procNotFound;
        *port = t.port;
        return noErr;
    }
    return look_up(t.pid, *t.bundle ? t.bundle : NULL, port);
}

OSStatus
ae_permission(const AEAddressDesc *target)
{
    mach_port_t port;
    OSStatus e = port_of(target, &port);
    if (!e)
        mach_port_deallocate(mach_task_self(), port);
    return e;
}

#pragma mark - Messages

/* Attributes that are the receiver's to make: no sender's word is taken for them. */
static bool
is_receivers(AEKeyword key)
{
    switch (key) {
    case keySenderPIDAttr: case keySenderEUIDAttr: case keySenderEGIDAttr: case keySenderUIDAttr: case keySenderGIDAttr:
    case keySenderAuditTokenAttr: case keyActualSenderAuditToken: case keySenderApplicationIdentifierEntitlementAttr:
    case keySenderApplicationSandboxed: case keyEventSourceAttr: case keyAddressAttr: case keyOriginalAddressAttr:
    case keyReplyPortAttr:
        return true;
    }
    return false;
}

static void
drop_receivers(struct ae_store *s)
{
    long kept = 0;
    for (long i = 0; i < s->attrs.count; i++) {
        if (is_receivers(s->attrs.v[i].key))
            AEDisposeDesc(&s->attrs.v[i].desc);
        else
            s->attrs.v[kept++] = s->attrs.v[i];
    }
    s->attrs.count = kept;
}

static void
set_attribute(struct ae_store *s, AEKeyword key, DescType type, const void *p, Size n)
{
    AEDesc d;
    if (ae_make_data(type, p, n, &d))
        return;
    ae_items_put(&s->attrs, key, &d);
    AEDisposeDesc(&d);
}

static void
set_attribute32(struct ae_store *s, AEKeyword key, DescType type, SInt32 v)
{
    set_attribute(s, key, type, &v, sizeof v);
}

/* Sends an event to a port, with a right for the reply (or none). `how` says what's done
   with the right to the port; a right to be moved is gone afterwards in any case. */
static OSStatus
send(const AppleEvent *event, mach_port_t to, mach_msg_type_name_t how, mach_port_t reply, mach_msg_type_name_t reply_how,
     mach_msg_timeout_t timeout)
{
    Size size = AESizeOfFlattenedDesc(event);
    vm_address_t bytes = 0;
    if (size > UINT32_MAX || vm_allocate(mach_task_self(), &bytes, (vm_size_t)size, VM_FLAGS_ANYWHERE))
        return memFullErr;
    AEFlattenDesc(event, (Ptr)bytes, size, NULL);
    struct message m = {
        .header = {
            .msgh_bits = MACH_MSGH_BITS_COMPLEX | MACH_MSGH_BITS(how, reply ? reply_how : 0),
            .msgh_size = sizeof m,
            .msgh_remote_port = to,
            .msgh_local_port = reply,
            .msgh_id = MESSAGE_ID,
        },
        .body = {1},
        .event = {(void *)bytes, false, MACH_MSG_VIRTUAL_COPY, 0, MACH_MSG_OOL_DESCRIPTOR, (mach_msg_size_t)size},
        .version = MESSAGE_VERSION,
    };
    kern_return_t kr = mach_msg(&m.header, MACH_SEND_MSG | MACH_SEND_TIMEOUT, sizeof m, 0, MACH_PORT_NULL, timeout, MACH_PORT_NULL);
    vm_deallocate(mach_task_self(), bytes, (vm_size_t)size);
    if (!kr)
        return noErr;
    if (kr == MACH_SEND_TIMED_OUT || kr == MACH_SEND_INTERRUPTED)
        mach_msg_destroy(&m.header); /* it came back, with its rights and a copy of the bytes */
    return kr == MACH_SEND_TIMED_OUT ? errAETimeout : kr == MACH_SEND_INVALID_DEST ? procNotFound : connectionInvalid;
}

OSStatus
ae_send_reply(AppleEvent *to, const AppleEvent *content)
{
    struct ae_store *s = ae_store(to);
    mach_port_t port = s->reply_port;
    mach_port_type_t type = 0;
    s->reply_port = MACH_PORT_NULL;
    if (mach_port_type(mach_task_self(), port, &type))
        return connectionInvalid;
    AppleEvent copy;
    OSStatus e = AEDuplicateDesc(content, &copy);
    if (e)
        return e;
    drop_receivers(ae_store(&copy));
    /* (a send-once right always takes a message; a queue may be full) */
    e = send(&copy, port, type & MACH_PORT_TYPE_SEND_ONCE ? MACH_MSG_TYPE_MOVE_SEND_ONCE : MACH_MSG_TYPE_MOVE_SEND, MACH_PORT_NULL, 0, 1000);
    AEDisposeDesc(&copy);
    return e;
}

/* The audit token the kernel put after a message, if the receiver asked for one. */
static bool
sender_of(const mach_msg_header_t *h, audit_token_t *token)
{
    const mach_msg_audit_trailer_t *t = (const void *)((const char *)h + round_msg(h->msgh_size));
    if (t->msgh_trailer_type != MACH_MSG_TRAILER_FORMAT_0 || t->msgh_trailer_size < sizeof *t)
        return false;
    *token = t->msgh_audit;
    return true;
}

/* The files the event names may be opened by this process now: Launch Services' tokens. */
static void
consume_extensions(struct ae_store *s)
{
    struct ae_item *it = ae_find(&s->attrs, kFinchAEExtensionsAttr);
    if (!it)
        return;
    Size n;
    const char *p = ae_bytes(&it->desc, &n);
    char *tokens = strndup(p, n), *next = tokens, *token;
    while (tokens && (token = strsep(&next, ",")))
        if (*token)
            sandbox_extension_consume(token);
    free(tokens);
    long i = it - s->attrs.v;
    AEDisposeDesc(&it->desc);
    memmove(it, it + 1, (s->attrs.count - i - 1) * sizeof *it);
    s->attrs.count--;
}

/* Is this one of ours, as a whole? */
static bool
well_formed(const mach_msg_header_t *h)
{
    const struct message *m = (const struct message *)h;
    return h->msgh_id == MESSAGE_ID && h->msgh_size == sizeof *m && (h->msgh_bits & MACH_MSGH_BITS_COMPLEX) &&
           m->body.msgh_descriptor_count == 1 && m->event.type == MACH_MSG_OOL_DESCRIPTOR && m->version == MESSAGE_VERSION;
}

/* The right to answer went with the request for more time: this is another. */
static void
give_time(mach_msg_header_t *h)
{
    mach_msg_header_t m = {
        .msgh_bits = MACH_MSGH_BITS_SET(MACH_MSG_TYPE_MOVE_SEND_ONCE, MACH_MSG_TYPE_MAKE_SEND_ONCE, 0, 0),
        .msgh_size = sizeof m,
        .msgh_remote_port = h->msgh_remote_port,
        .msgh_local_port = h->msgh_local_port,
        .msgh_id = TIMER_ID,
    };
    if (MACH_MSGH_BITS_REMOTE(h->msgh_bits) != MACH_MSG_TYPE_PORT_SEND_ONCE || mach_msg(&m, MACH_SEND_MSG, sizeof m, 0, MACH_PORT_NULL, 0, MACH_PORT_NULL))
        mach_msg_destroy(h);
}

/* For HIToolbox: the sender of the event this is the reply to is to wait its whole time again. */
FINCH_EXPORT OSErr
_FinchAEResetTimer(const AppleEvent *reply)
{
    struct ae_store *s = reply ? ae_store(reply) : NULL;
    if (!s || s->kind != AE_EVENT)
        return errAEReplyNotValid;
    if (!s->reply_port)
        return procNotFound; /* (nobody waits for it) */
    mach_port_t own;
    if (mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &own))
        return memFullErr;
    struct {
        mach_msg_header_t header;
        mach_msg_max_trailer_t trailer;
    } m = {{
        .msgh_bits = MACH_MSGH_BITS_SET(MACH_MSG_TYPE_MOVE_SEND_ONCE, MACH_MSG_TYPE_MAKE_SEND_ONCE, 0, 0),
        .msgh_size = sizeof m.header,
        .msgh_remote_port = s->reply_port,
        .msgh_local_port = own,
        .msgh_id = TIMER_ID,
    }};
    mach_port_type_t type = 0;
    if (mach_port_type(mach_task_self(), s->reply_port, &type) || !(type & MACH_PORT_TYPE_SEND_ONCE)) {
        mach_port_mod_refs(mach_task_self(), own, MACH_PORT_RIGHT_RECEIVE, -1);
        return noErr; /* (a port of its own to answer to: it sees to the time itself) */
    }
    kern_return_t kr = mach_msg(&m.header, MACH_SEND_MSG | MACH_RCV_MSG | MACH_RCV_TIMEOUT, sizeof m.header, sizeof m, own, 5000, MACH_PORT_NULL);
    s->reply_port = MACH_PORT_NULL;
    if (!kr && m.header.msgh_id == TIMER_ID)
        s->reply_port = m.header.msgh_remote_port;
    else if (!kr)
        mach_msg_destroy(&m.header);
    mach_port_mod_refs(mach_task_self(), own, MACH_PORT_RIGHT_RECEIVE, -1);
    return s->reply_port ? noErr : connectionInvalid;
}

OSStatus
AEDecodeMessage(mach_msg_header_t *header, AppleEvent *event, AppleEvent *reply)
{
    if (!header || !event)
        return paramErr;
    AEInitializeDesc(event);
    if (reply)
        AEInitializeDesc(reply);
    if (!well_formed(header)) {
        if (header->msgh_id == TIMER_ID && header->msgh_size == sizeof *header)
            give_time(header);
        else
            mach_msg_destroy(header);
        return paramErr;
    }
    struct message *m = (struct message *)header;
    audit_token_t token;
    bool known = sender_of(header, &token);
    mach_port_t answer_to = header->msgh_remote_port;
    OSStatus e = AEUnflattenDescFromBytes(m->event.address, m->event.size, event);
    struct ae_store *s = ae_store(event);
    if (!e && (!s || s->kind != AE_EVENT))
        e = errAENotAppleEvent;
    if (e) {
        AEDisposeDesc(event);
        mach_msg_destroy(header);
        return e;
    }
    header->msgh_remote_port = MACH_PORT_NULL; /* taken */
    mach_msg_destroy(header);

    drop_receivers(s);
    SInt16 source = kAELocalProcess;
    pid_t pid = known ? (pid_t)token.val[TOKEN_PID] : 0;
    ProcessSerialNumber psn = {known, (UInt32)pid}, self = {1, (UInt32)getpid()};
    set_attribute(s, keyAddressAttr, typeProcessSerialNumber, &psn, sizeof psn);
    set_attribute(s, keyOriginalAddressAttr, typeProcessSerialNumber, &psn, sizeof psn);
    set_attribute(s, keyEventSourceAttr, typeSInt16, &source, sizeof source);
    if (known) {
        set_attribute(s, keyActualSenderAuditToken, typeAuditToken, &token, sizeof token);
        set_attribute(s, keySenderAuditTokenAttr, typeAuditToken, &token, sizeof token);
        set_attribute32(s, keySenderPIDAttr, typeSInt32, pid);
        set_attribute32(s, keySenderEUIDAttr, typeSInt32, (SInt32)token.val[TOKEN_EUID]);
        set_attribute32(s, keySenderEGIDAttr, typeSInt32, (SInt32)token.val[TOKEN_EGID]);
        set_attribute32(s, keySenderUIDAttr, typeSInt32, (SInt32)token.val[TOKEN_RUID]);
        set_attribute32(s, keySenderGIDAttr, typeSInt32, (SInt32)token.val[TOKEN_RGID]);
    }
    consume_extensions(s);
    if (!MACH_PORT_VALID(answer_to))
        return noErr;
    set_attribute(s, keyReplyPortAttr, typeMachPort, &answer_to, sizeof answer_to);
    s->reply_port = answer_to;
    if (!reply)
        return noErr;
    SInt32 rid = 0, tid = 0;
    DescType t;
    Size n;
    AEGetAttributePtr(event, keyReturnIDAttr, typeSInt32, &t, &rid, sizeof rid, &n);
    AEGetAttributePtr(event, keyTransactionIDAttr, typeSInt32, &t, &tid, sizeof tid, &n);
    AEAddressDesc back;
    ae_make_data(typeProcessSerialNumber, &psn, sizeof psn, &back);
    e = AECreateAppleEvent(kCoreEventClass, kAEAnswer, &back, (AEReturnID)rid, tid, reply);
    AEDisposeDesc(&back);
    if (e) {
        AEDisposeDesc(event);
        return e;
    }
    /* the right is the reply's now */
    s->reply_port = MACH_PORT_NULL;
    s = ae_store(reply);
    s->reply_port = answer_to;
    set_attribute(s, keyReplyPortAttr, typeMachPort, &answer_to, sizeof answer_to);
    set_attribute(s, keyOriginalAddressAttr, typeProcessSerialNumber, &self, sizeof self);
    return noErr;
}

OSStatus
AEProcessMessage(mach_msg_header_t *header)
{
    AppleEvent event, reply;
    bool suspended;
    OSStatus e = AEDecodeMessage(header, &event, &reply);
    if (e)
        return e;
    /* as macOS's: what a handler returns goes in the reply, and is returned only for an
       event it suspended */
    e = ae_handle(&event, &reply, &suspended);
    return suspended ? e : noErr;
}

#pragma mark - Receiving

struct incoming {
    AppleEvent event, reply;
};

/* HIToolbox's: takes an event for its queue (then it's processed or disposed of below), or not. */
static bool (*queue)(struct incoming *event, AEEventClass cls, AEEventID eid);
static CFRunLoopSourceRef source;
static pthread_mutex_t source_lock = PTHREAD_MUTEX_INITIALIZER;
static bool own_loop; /* the process reads the port itself */

/* The run loop mode that only has the port, for events handled while waiting for a reply. */
#define WAIT_MODE CFSTR("FinchAppleEventWait")

/* Processes an event from the queue: the handler's result. */
FINCH_EXPORT OSStatus
_FinchAEProcessIncoming(struct incoming *in)
{
    AppleEvent event = in->event, reply = in->reply;
    free(in);
    return ae_handle(&event, &reply, NULL);
}

FINCH_EXPORT void
_FinchAEDisposeIncoming(struct incoming *in)
{
    AEDisposeDesc(&in->event);
    AEDisposeDesc(&in->reply);
    free(in);
}

static void
handle(mach_msg_header_t *header, bool may_queue)
{
    struct incoming *in = calloc(1, sizeof *in);
    if (!in) {
        mach_msg_destroy(header);
        return;
    }
    if (AEDecodeMessage(header, &in->event, &in->reply)) {
        free(in);
        return;
    }
    if (queue && may_queue) {
        OSType cls = 0, eid = 0;
        DescType t;
        Size n;
        AEGetAttributePtr(&in->event, keyEventClassAttr, typeType, &t, &cls, 4, &n);
        AEGetAttributePtr(&in->event, keyEventIDAttr, typeType, &t, &eid, 4, &n);
        if (queue(in, cls, eid))
            return;
    }
    _FinchAEProcessIncoming(in);
}

static mach_port_t source_port(void *info) { return registered_port(); }

static void *
source_perform(void *message, CFIndex size, CFAllocatorRef allocator, void *info)
{
    handle(message, true);
    return NULL;
}

/* Events that come to this process are handled on its main run loop from now on. */
void
ae_listen(void)
{
    pthread_mutex_lock(&source_lock);
    if (!source && !own_loop) {
        CFRunLoopSourceContext1 c = {.version = 1, .getPort = source_port, .perform = source_perform};
        source = CFRunLoopSourceCreate(NULL, 0, (CFRunLoopSourceContext *)&c);
        CFRunLoopAddSource(CFRunLoopGetMain(), source, kCFRunLoopCommonModes);
        CFRunLoopAddSource(CFRunLoopGetMain(), source, WAIT_MODE);
    }
    pthread_mutex_unlock(&source_lock);
}

mach_port_t
AEGetRegisteredMachPort(void)
{
    /* The process may receive from it, unless HIToolbox does (as its header says). */
    pthread_mutex_lock(&source_lock);
    if (!queue) {
        own_loop = true;
        if (source) {
            CFRunLoopSourceInvalidate(source);
            CFRelease(source);
            source = NULL;
        }
    }
    pthread_mutex_unlock(&source_lock);
    return registered_port();
}

/* HIToolbox or AppKit is in charge of the port: the main run loop has it whatever came before. */
FINCH_EXPORT void
_FinchAETakeOver(bool (*take)(struct incoming *, AEEventClass, AEEventID))
{
    pthread_mutex_lock(&source_lock);
    own_loop = false;
    if (take)
        queue = take;
    pthread_mutex_unlock(&source_lock);
    ae_listen();
}

/* The process asks for the event it was opened with. macOS makes an 'oapp' for one that Launch
   Services didn't start; so does this, once, and it comes the way the others do. */
FINCH_EXPORT void
_FinchAEStartApplication(void)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        mach_port_t port = registered_port();
        AEAddressDesc to;
        AppleEvent event;
        if (launched || ae_make_data(typeMachPort, &port, sizeof port, &to))
            return;
        if (!AECreateAppleEvent(kCoreEventClass, kAEOpenApplication, &to, kAutoGenerateReturnID, kAnyTransactionID, &event)) {
            ae_send(&event, NULL, kAENoReply, TICKS_PER_SECOND);
            AEDisposeDesc(&event);
        }
        AEDisposeDesc(&to);
    });
}

/* Handles the events that are waiting, without running the run loop: those an app was
   launched with, before it has finished launching. How many there were. */
FINCH_EXPORT long
_FinchAEProcessPending(void)
{
    struct received r;
    long count = 0;
    for (;; count++) {
        kern_return_t kr = mach_msg(&r.m.header, RECEIVE_OPTIONS | MACH_RCV_TIMEOUT, 0, sizeof r, registered_port(), 0, MACH_PORT_NULL);
        if (kr == MACH_RCV_TOO_LARGE)
            continue; /* (not one of ours; it's gone) */
        if (kr)
            return count;
        handle(&r.m.header, false);
    }
}

/* Handles the first event that is waiting: its handler's result, or noOutstandingHLE for none. */
FINCH_EXPORT OSStatus
_FinchAEProcessNext(void)
{
    struct received r;
    for (;;) {
        kern_return_t kr = mach_msg(&r.m.header, RECEIVE_OPTIONS | MACH_RCV_TIMEOUT, 0, sizeof r, registered_port(), 0, MACH_PORT_NULL);
        if (kr == MACH_RCV_TOO_LARGE)
            continue;
        if (kr)
            return noOutstandingHLE;
        struct incoming in;
        if (!AEDecodeMessage(&r.m.header, &in.event, &in.reply))
            return ae_handle(&in.event, &in.reply, NULL);
    }
}

#pragma mark - Sending

static mach_msg_timeout_t
left_until(uint64_t end)
{
    uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    uint64_t ms = now >= end ? 0 : (end - now + NSEC_PER_MSEC - 1) / NSEC_PER_MSEC;
    return ms > UINT32_MAX ? UINT32_MAX : (mach_msg_timeout_t)ms;
}

/* Waits for the answer to a call on its own port. */
static OSStatus
wait_for_reply(mach_port_t port, uint64_t end, uint64_t whole, bool others, AppleEvent *reply)
{
    struct received r;
    for (;;) {
        mach_msg_timeout_t left = left_until(end);
        /* kAEProcessNonReplyEvents: let the main run loop's events in now and then */
        kern_return_t kr = mach_msg(&r.m.header, RECEIVE_OPTIONS | MACH_RCV_TIMEOUT, 0, sizeof r, port,
                                    others && left > 10 ? 10 : left, MACH_PORT_NULL);
        if (kr == MACH_RCV_INTERRUPTED)
            continue;
        if (kr == MACH_RCV_TIMED_OUT) {
            if (!left_until(end))
                return errAETimeout;
            if (others)
                CFRunLoopRunInMode(WAIT_MODE, 0, true);
            continue;
        }
        if (kr)
            return connectionInvalid;
        if (r.m.header.msgh_id == MACH_NOTIFY_SEND_ONCE)
            return connectionInvalid; /* the receiver is gone, or dropped the event */
        if (r.m.header.msgh_id == TIMER_ID && r.m.header.msgh_size == sizeof r.m.header) {
            give_time(&r.m.header);
            if (end != UINT64_MAX)
                end = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + whole;
            continue;
        }
        return AEDecodeMessage(&r.m.header, reply, NULL);
    }
}

OSStatus
ae_send(const AppleEvent *event, AppleEvent *reply, AESendMode mode, long ticks)
{
    mach_port_t to;
    OSStatus e = port_of(&ae_find(&ae_store(event)->attrs, keyAddressAttr)->desc, &to);
    if (e)
        return e;
    int wants = mode & kAEWaitReply;
    uint64_t end = UINT64_MAX;
    if (ticks == kAEDefaultTimeout)
        ticks = DEFAULT_SECONDS * TICKS_PER_SECOND;
    uint64_t whole = ticks > 0 ? (uint64_t)ticks * NSEC_PER_SEC / TICKS_PER_SECOND : 0;
    if (ticks > 0)
        end = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + whole;

    mach_port_t back = MACH_PORT_NULL, own = MACH_PORT_NULL;
    mach_msg_type_name_t back_how = MACH_MSG_TYPE_MAKE_SEND_ONCE;
    if (wants == kAEWaitReply) {
        if (mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &own)) {
            mach_port_deallocate(mach_task_self(), to);
            return memFullErr;
        }
        back = own;
    } else if (wants == kAEQueueReply) {
        /* to the port the caller names (keyReplyPortAttr), or its events' */
        struct ae_item *it = ae_find(&ae_store(event)->attrs, keyReplyPortAttr);
        mach_port_type_t type = 0;
        if (it && it->desc.descriptorType == typeMachPort) {
            AEGetDescData(&it->desc, &back, sizeof back);
            if (mach_port_type(mach_task_self(), back, &type) || !(type & (MACH_PORT_TYPE_SEND | MACH_PORT_TYPE_RECEIVE))) {
                mach_port_deallocate(mach_task_self(), to);
                return paramErr;
            }
            if (!(type & MACH_PORT_TYPE_RECEIVE))
                back_how = MACH_MSG_TYPE_COPY_SEND;
        } else {
            back = registered_port();
            ae_listen();
        }
    }

    AppleEvent copy;
    if (!(e = AEDuplicateDesc(event, &copy))) {
        struct ae_store *s = ae_store(&copy);
        drop_receivers(s);
        set_attribute32(s, keyTimeoutAttr, typeSInt32, (SInt32)ticks);
        set_attribute32(s, keyInteractLevelAttr, typeSInt32, mode & 0x70);
        set_attribute32(s, keyReplyRequestedAttr, typeSInt32, back != MACH_PORT_NULL);
        e = send(&copy, to, MACH_MSG_TYPE_COPY_SEND, back, back_how, left_until(end));
        AEDisposeDesc(&copy);
    }
    mach_port_deallocate(mach_task_self(), to);
    if (own) {
        AppleEvent answer = {typeNull, NULL};
        if (!e)
            e = wait_for_reply(own, end, whole, (mode & kAEProcessNonReplyEvents) && pthread_main_np(), &answer);
        mach_port_mod_refs(mach_task_self(), own, MACH_PORT_RIGHT_RECEIVE, -1);
        if (reply)
            *reply = answer;
        else
            AEDisposeDesc(&answer);
    }
    return e;
}

#pragma mark - Launch Services' events

/* For Launch Services and NSWorkspace: is there a server, so that apps can be sent things? */
FINCH_EXPORT bool
_FinchAEAvailable(void)
{
    xpc_object_t m = request(AED_PING, 0), reply = ask(m);
    xpc_release(m);
    if (reply)
        xpc_release(reply);
    return reply != NULL;
}

/* A process just made, that hasn't run yet: events sent to it from now on wait for it. */
FINCH_EXPORT bool
_FinchAEPrepareLaunch(pid_t pid)
{
    xpc_object_t m = request(AED_LAUNCH, pid), reply = ask(m);
    xpc_release(m);
    bool ok = reply && !xpc_dictionary_get_int64(reply, AED_ERROR);
    if (reply)
        xpc_release(reply);
    return ok;
}

static OSStatus
send_open(pid_t pid, AEEventClass cls, AEEventID eid, const AEDesc *direct, CFStringRef extensions, bool activate)
{
    AEAddressDesc to;
    AppleEvent event;
    OSStatus e = ae_make_data(typeKernelProcessID, &pid, sizeof pid, &to);
    if (!e)
        e = AECreateAppleEvent(cls, eid, &to, kAutoGenerateReturnID, kAnyTransactionID, &event);
    AEDisposeDesc(&to);
    if (e)
        return e;
    if (direct)
        AEPutParamDesc(&event, keyDirectObject, direct);
    struct ae_store *s = ae_store(&event);
    if (extensions) {
        CFDataRef d = CFStringCreateExternalRepresentation(NULL, extensions, kCFStringEncodingUTF8, 0);
        if (d) {
            set_attribute(s, kFinchAEExtensionsAttr, typeUTF8Text, CFDataGetBytePtr(d), CFDataGetLength(d));
            CFRelease(d);
        }
    }
    if (activate)
        set_attribute32(s, kFinchAEActivateAttr, typeSInt32, 1);
    e = AESendMessage(&event, NULL, kAENoReply | kAECanInteract | kAECanSwitchLayer, 5 * TICKS_PER_SECOND);
    AEDisposeDesc(&event);
    return e;
}

/*
 * Sends an app what Launch Services opens it with: the files in one 'odoc' (or to print them,
 * 'pdoc') event and each other URL in a 'GURL' one, or with nothing to open 'oapp' as it's
 * launched and 'rapp' if it runs already. The sandbox extensions for the files go along, and
 * whether the app should come to the front. A file viewer that's to show where files are, not open
 * them, hears Finder's event for it.
 */
FINCH_EXPORT OSStatus
_FinchAESendOpen(pid_t pid, CFArrayRef urls, uint32_t flags, CFStringRef extensions)
{
    bool activate = flags & kFinchAEOpenActivates;
    CFIndex count = urls ? CFArrayGetCount(urls) : 0;
    if (!count)
        return send_open(pid, kCoreEventClass, flags & kFinchAEOpenLaunches ? kAEOpenApplication : kAEReopenApplication, NULL, NULL,
                         activate);
    AEDescList files;
    long file_count = 0;
    OSStatus e = AECreateList(NULL, 0, false, &files);
    for (CFIndex i = 0; i < count && !e; i++) {
        CFURLRef url = CFArrayGetValueAtIndex(urls, i);
        CFStringRef scheme = CFURLCopyScheme(url);
        bool file = scheme && CFStringCompare(scheme, CFSTR("file"), kCFCompareCaseInsensitive) == kCFCompareEqualTo;
        if (scheme)
            CFRelease(scheme);
        if (!file)
            continue;
        CFURLRef absolute = CFURLCopyAbsoluteURL(url);
        CFDataRef d = absolute ? CFURLCreateData(NULL, absolute, kCFStringEncodingUTF8, true) : NULL;
        e = d ? AEPutPtr(&files, 0, typeFileURL, CFDataGetBytePtr(d), CFDataGetLength(d)) : memFullErr;
        file_count++;
        if (d)
            CFRelease(d);
        if (absolute)
            CFRelease(absolute);
    }
    if (!e && file_count)
        e = flags & kFinchAEOpenReveals
                ? send_open(pid, kAEMiscStandards, kAEMakeObjectsVisible, &files, NULL, activate)
                : send_open(pid, kCoreEventClass, flags & kFinchAEOpenPrints ? kAEPrintDocuments : kAEOpenDocuments, &files, extensions, activate);
    AEDisposeDesc(&files);
    for (CFIndex i = 0; i < count && !e; i++) {
        CFURLRef url = CFArrayGetValueAtIndex(urls, i), absolute = CFURLCopyAbsoluteURL(url);
        CFStringRef text = absolute ? CFURLGetString(absolute) : NULL;
        CFDataRef d = text && !CFStringHasPrefix(text, CFSTR("file:")) ? CFStringCreateExternalRepresentation(NULL, text, kCFStringEncodingUTF8, 0)
                                                                      : NULL;
        if (d) {
            AEDesc direct;
            e = ae_make_data(typeChar, CFDataGetBytePtr(d), CFDataGetLength(d), &direct);
            if (!e)
                e = send_open(pid, kInternetEventClass, kAEGetURL, &direct, NULL, activate);
            AEDisposeDesc(&direct);
            CFRelease(d);
        }
        if (absolute)
            CFRelease(absolute);
    }
    return e;
}
