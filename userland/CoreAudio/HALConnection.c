/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * CoreAudio's connection to finch-audiod (docs/design/AUDIO.md): made when something first asks for
 * it, again after a fork or if the server went. macOS's audio server has the same service name, so
 * the name is only used where Finch's job is installed; elsewhere (a test on macOS)
 * FINCH_AUDIO_SERVICE has to name a private server, or there are no devices.
 */
#include "HALInternal.h"
#include <dispatch/dispatch.h>
#include <mach/mig.h>
#include <pthread.h>
#include <servers/bootstrap.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static mach_port_t server; /* a send right to our own port there */
static pid_t connected_pid;
static dispatch_source_t changes, death;

dispatch_queue_t
HALNotificationQueue(void)
{
    static dispatch_once_t once;
    static dispatch_queue_t queue;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("com.apple.audio.HALC_PropertyListener", DISPATCH_QUEUE_SERIAL);
    });
    return queue;
}

static const char *
service_name(void)
{
    static dispatch_once_t once;
    static const char *name;
    dispatch_once(&once, ^{
        const char *private = getenv(FINCH_AUDIO_SERVICE_ENV);
        if (private && private[0])
            name = strdup(private);
        else if (!access(FINCH_AUDIO_MARKER, F_OK))
            name = FINCH_AUDIO_SERVICE;
    });
    return name;
}

static void
read_changes(mach_port_t port)
{
    struct {
        FinchAudioChange change;
        mach_msg_max_trailer_t trailer;
    } m;
    while (!mach_msg(&m.change.header, MACH_RCV_MSG | MACH_RCV_TIMEOUT, 0, sizeof m, port, 0, MACH_PORT_NULL)) {
        if (m.change.header.msgh_id == FINCH_AUDIO_MESSAGE + 2 && m.change.header.msgh_size == sizeof m.change)
            HALPropertyChanged(m.change.object, &m.change.address);
        else
            mach_msg_destroy(&m.change.header);
    }
}

static mach_msg_return_t
exchange(mach_port_t to, FinchAudioRequest *q, uint32_t bytes, FinchAudioReply *r)
{
    union {
        FinchAudioReply r;
        uint8_t room[sizeof(FinchAudioReply) + sizeof(mach_msg_max_trailer_t)];
    } in;
    mach_port_t reply = mig_get_reply_port();
    q->header.msgh_bits = MACH_MSGH_BITS_SET(MACH_MSG_TYPE_COPY_SEND, MACH_MSG_TYPE_MAKE_SEND_ONCE, 0, MACH_MSGH_BITS_COMPLEX);
    q->header.msgh_remote_port = to;
    q->header.msgh_local_port = reply;
    q->header.msgh_voucher_port = MACH_PORT_NULL;
    q->header.msgh_id = FINCH_AUDIO_MESSAGE;
    q->header.msgh_size = (mach_msg_size_t)(offsetof(FinchAudioRequest, bytes) + ((bytes + 3) & ~3u));
    q->body.msgh_descriptor_count = 1;
    q->port.type = MACH_MSG_PORT_DESCRIPTOR;
    if (!q->port.disposition)
        q->port.disposition = MACH_MSG_TYPE_COPY_SEND;
    mach_msg_return_t kr = mach_msg(&q->header, MACH_SEND_MSG, q->header.msgh_size, 0, MACH_PORT_NULL, 0, MACH_PORT_NULL);
    if (kr)
        return kr;
    kr = mach_msg(&in.r.header, MACH_RCV_MSG, 0, sizeof in, reply, 0, MACH_PORT_NULL);
    if (kr) {
        mig_dealloc_reply_port(reply);
        return kr;
    }
    if (in.r.header.msgh_id != FINCH_AUDIO_MESSAGE + 1 || in.r.header.msgh_size < offsetof(FinchAudioReply, bytes) ||
        in.r.size > in.r.header.msgh_size - offsetof(FinchAudioReply, bytes)) {
        mach_msg_destroy(&in.r.header);
        return MACH_SEND_INVALID_DEST; /* (the server went before it answered) */
    }
    if (r)
        memcpy(r, &in.r, offsetof(FinchAudioReply, bytes) + in.r.size);
    else if (MACH_PORT_VALID(in.r.port.name))
        mach_port_deallocate(mach_task_self(), in.r.port.name);
    return in.r.status;
}

/* (under lock) */
static void
disconnect(bool forked)
{
    if (!forked && server) {
        mach_port_deallocate(mach_task_self(), server);
        if (changes) {
            dispatch_source_cancel(changes);
            dispatch_release(changes);
        }
        if (death) {
            dispatch_source_cancel(death);
            dispatch_release(death);
        }
    }
    server = MACH_PORT_NULL;
    changes = death = NULL;
}

static mach_port_t
connection(void)
{
    const char *name = service_name();
    if (!name)
        return MACH_PORT_NULL;
    pthread_mutex_lock(&lock);
    if (server && connected_pid != getpid())
        disconnect(true);
    mach_port_t service = MACH_PORT_NULL, notify = MACH_PORT_NULL;
    if (!server && !bootstrap_look_up(bootstrap_port, name, &service)) {
        FinchAudioRequest q = {.op = FinchAudioConnect};
        FinchAudioReply r;
        CFBundleRef bundle = CFBundleGetMainBundle();
        CFStringRef identifier = bundle ? CFBundleGetIdentifier(bundle) : NULL;
        if (identifier && CFStringGetCString(identifier, (char *)q.bytes, 256, kCFStringEncodingUTF8))
            q.dataSize = (uint32_t)strlen((char *)q.bytes);
        mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &notify);
        mach_port_limits_t limits = {.mpl_qlimit = MACH_PORT_QLIMIT_LARGE};
        mach_port_set_attributes(mach_task_self(), notify, MACH_PORT_LIMITS_INFO, (mach_port_info_t)&limits,
                                 MACH_PORT_LIMITS_INFO_COUNT);
        q.port.name = notify;
        q.port.disposition = MACH_MSG_TYPE_MAKE_SEND;
        if (!exchange(service, &q, q.dataSize, &r) && MACH_PORT_VALID(r.port.name)) {
            server = r.port.name;
            connected_pid = getpid();
            changes = dispatch_source_create(DISPATCH_SOURCE_TYPE_MACH_RECV, notify, 0, HALNotificationQueue());
            dispatch_source_set_event_handler(changes, ^{
                read_changes(notify);
            });
            dispatch_source_set_cancel_handler(changes, ^{
                mach_port_mod_refs(mach_task_self(), notify, MACH_PORT_RIGHT_RECEIVE, -1);
            });
            dispatch_resume(changes);
            mach_port_t died = server;
            death = dispatch_source_create(DISPATCH_SOURCE_TYPE_MACH_SEND, died, DISPATCH_MACH_SEND_DEAD, HALNotificationQueue());
            dispatch_source_set_event_handler(death, ^{
                pthread_mutex_lock(&lock);
                bool ours = server == died;
                if (ours)
                    disconnect(false);
                pthread_mutex_unlock(&lock);
                if (ours)
                    HALServerDied();
            });
            dispatch_resume(death);
        } else {
            mach_port_mod_refs(mach_task_self(), notify, MACH_PORT_RIGHT_RECEIVE, -1);
        }
        mach_port_deallocate(mach_task_self(), service);
    }
    mach_port_t p = server;
    if (p)
        mach_port_mod_refs(mach_task_self(), p, MACH_PORT_RIGHT_SEND, 1); /* (the caller's own, while it asks) */
    pthread_mutex_unlock(&lock);
    return p;
}

OSStatus
HALRequest(uint32_t op, uint32_t mode, AudioObjectID object, const AudioObjectPropertyAddress *address, const void *qualifier,
           uint32_t qualifierSize, const void *data, uint32_t dataSize, FinchAudioReply *reply)
{
    if (qualifierSize > FINCH_AUDIO_BYTES || dataSize > FINCH_AUDIO_BYTES - qualifierSize)
        return kAudioHardwareBadPropertySizeError;
    for (int attempt = 0; attempt < 2; attempt++) {
        mach_port_t to = connection();
        if (!to)
            return HALNoServer;
        FinchAudioRequest q;
        memset(&q, 0, offsetof(FinchAudioRequest, bytes));
        q.op = op;
        q.mode = mode;
        q.object = object;
        if (address)
            q.selector = address->mSelector, q.scope = address->mScope, q.element = address->mElement;
        q.qualifierSize = qualifierSize;
        q.dataSize = dataSize;
        if (qualifierSize)
            memcpy(q.bytes, qualifier, qualifierSize);
        if (dataSize)
            memcpy(q.bytes + qualifierSize, data, dataSize);
        OSStatus e = exchange(to, &q, qualifierSize + dataSize, reply);
        mach_port_deallocate(mach_task_self(), to);
        if (e != MACH_SEND_INVALID_DEST && e != MACH_RCV_PORT_DIED)
            return e;
        pthread_mutex_lock(&lock);
        bool ours = server == to;
        if (ours)
            disconnect(false);
        pthread_mutex_unlock(&lock);
        if (ours)
            dispatch_async(HALNotificationQueue(), ^{
                HALServerDied();
            });
    }
    return HALNoServer;
}

CFDataRef
HALCopyPlistData(CFTypeRef plist)
{
    return CFPropertyListCreateData(NULL, plist, kCFPropertyListBinaryFormat_v1_0, 0, NULL);
}
