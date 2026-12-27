/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The broker of layer contexts (docs/design/QUARTZCORE.md, "Showing another process's
 * layers"): a CAContext's process sends each commit of its layer tree here, and the processes
 * whose CALayerHosts show the context get the last one. It doesn't look at the trees or the
 * surfaces, only passes them on, and runs on a thread of its own, apart from the compositor.
 *
 * What it promises:
 *   - IDs are random, and only the connection that made a context can commit to it.
 *   - A process gets the commits that are ready together as one batch, and the next batch only
 *     once it has said that it shows this one: commits in between are never sent.
 *   - A commit is released (its process told, so that its surfaces can be drawn in again) once
 *     a newer one took its place and no process shows it.
 *   - A commit with a fence waits, and those after it with it, until nobody holds the fence any
 *     more; commits that waited for the same fence go out in the same batch. After a second
 *     they go anyway, so that a process that hangs can't freeze another's content.
 *   - A process that goes away takes its contexts with it; its hosts are told.
 */
#include "FinchRSProtocol.h"
#include <algorithm>
#include <deque>
#include <mach/notify.h>
#include <map>
#include <math.h>
#include <memory>
#include <pthread.h>
#include <set>
#include <time.h>
#include <vector>

void contexts_start(const char *socket_path);
bool server_admits(uid_t uid);

static const double kFenceTimeout = 1;
static const size_t kMaxContexts = 4096, kMaxSubscriptions = 4096, kMaxSurfaces = 65536; /* of one process */

namespace {
struct Client;

/* A context's tree as committed; freed, and its process told, when nothing refers to it. */
struct Commit {
    uint32_t context;
    mach_port_t owner; /* the connection it came by */
    uint64_t sequence;
    std::vector<mach_port_t> ports;
    void *data = nullptr;
    size_t size = 0;
    std::set<mach_port_t> fences; /* not yet passed */
    double deadline = 0;
    ~Commit();
};
typedef std::shared_ptr<Commit> CommitRef;

struct Context {
    Client *owner;
    CommitRef current;
    std::deque<CommitRef> waiting; /* for fences, in order */
    int hosts = 0;                 /* processes that show it */
};

/* One process's view of a context it hosts. */
struct Subscription {
    CommitRef shown, sent;
    bool gone_sent = false;
};

struct Client {
    mach_port_t connection; /* where it sends */
    mach_port_t notify;     /* where it listens */
    uint32_t batch = 0;     /* the last one sent; */
    bool waiting = false;   /* and it isn't acknowledged */
    bool deaf = false;      /* it doesn't take its messages: to be dropped */
    std::map<uint32_t, Subscription> hosted;
    std::set<uint32_t> contexts;
    std::map<uint32_t, mach_port_t> surfaces; /* global ones it made */
    std::deque<FRSMessage> late; /* small messages it had no room for */
    /* surfaces that came ahead of a commit, by its context: its sequence, and their ports */
    std::map<uint32_t, std::pair<uint64_t, std::vector<mach_port_t>>> ahead;
    size_t ahead_count = 0;
};

struct Fence {
    uint32_t context; /* that made it */
};
}  // namespace

static mach_port_t service, everything; /* the port to say hello to; the set of all ports */
static std::map<mach_port_t, Client *> clients;
static std::map<uint32_t, Context> contexts;
static std::map<mach_port_t, Fence> fences;

static double
now(void)
{
    return (double)clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e9;
}

/* A port to receive on, in the set, that says when its last sender goes. */
static mach_port_t
new_port(void)
{
    mach_port_t p = MACH_PORT_NULL, previous = MACH_PORT_NULL;
    if (mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &p) != KERN_SUCCESS)
        return MACH_PORT_NULL;
    mach_port_limits_t limits = {256};
    mach_port_set_attributes(mach_task_self(), p, MACH_PORT_LIMITS_INFO, (mach_port_info_t)&limits, MACH_PORT_LIMITS_INFO_COUNT);
    mach_port_request_notification(mach_task_self(), p, MACH_NOTIFY_NO_SENDERS, 1, p, MACH_MSG_TYPE_MAKE_SEND_ONCE, &previous);
    mach_port_insert_member(mach_task_self(), p, everything);
    return p;
}

static void
drop_receive(mach_port_t p)
{
    mach_port_mod_refs(mach_task_self(), p, MACH_PORT_RIGHT_RECEIVE, -1);
}

/* A message without rights, now or when there's room. */
static void
tell(Client *c, const FRSMessage &m)
{
    if (c->late.size() < 65536)
        c->late.push_back(m);
    while (!c->late.empty()) {
        FRSMessage out = c->late.front();
        if (FRSSend(&out, c->notify, MACH_PORT_NULL, 0) == MACH_SEND_TIMED_OUT)
            return;
        c->late.pop_front();
    }
}

Commit::~Commit()
{
    for (mach_port_t p : ports)
        if (MACH_PORT_VALID(p))
            mach_port_deallocate(mach_task_self(), p);
    if (data)
        vm_deallocate(mach_task_self(), (vm_address_t)data, size);
    auto it = clients.find(owner);
    if (it == clients.end())
        return;
    FRSMessage m;
    FRSPrepare(&m, FRS_RELEASED);
    m.context = context;
    m.sequence = sequence;
    tell(it->second, m);
}

/* A message's surfaces, taken out of it. */
static void
take_ports(FRSMessage &m, std::vector<mach_port_t> &into)
{
    for (uint32_t i = 0; i < m.count; i++) {
        into.push_back(m.ports[i].name);
        m.ports[i].name = MACH_PORT_NULL;
    }
}

static void
forget_ahead(Client *c, uint32_t context)
{
    auto it = c->ahead.find(context);
    if (it == c->ahead.end())
        return;
    for (mach_port_t p : it->second.second)
        if (MACH_PORT_VALID(p))
            mach_port_deallocate(mach_task_self(), p);
    c->ahead_count -= it->second.second.size();
    c->ahead.erase(it);
}

/* Commits whose fences have passed take their place, in order. */
static void
settle(Context &x)
{
    while (!x.waiting.empty() && (x.waiting.front()->fences.empty() || now() >= x.waiting.front()->deadline)) {
        x.current = x.waiting.front();
        x.waiting.pop_front();
    }
}

/* Whether a host has yet to hear of what its context shows, or that there's none. */
static bool
news(uint32_t id, const Subscription &s)
{
    auto it = contexts.find(id);
    if (it == contexts.end())
        return !s.gone_sent && s.shown;
    return it->second.current && it->second.current != s.shown;
}

/* What's new to a process, if it is ready for it: one batch. */
static void
update(Client *c)
{
    if (c->waiting)
        return;
    std::vector<uint32_t> list;
    for (auto &kv : c->hosted)
        if (news(kv.first, kv.second))
            list.push_back(kv.first);
    if (list.empty())
        return;
    uint32_t batch = ++c->batch;
    size_t left = list.size();
    for (uint32_t id : list) {
        Subscription &s = c->hosted[id];
        FRSMessage m;
        const mach_port_t *ports = nullptr;
        uint32_t count = 0;
        FRSPrepare(&m, FRS_UPDATE);
        m.context = id;
        m.batch = batch;
        m.remaining = (uint32_t)--left;
        auto it = contexts.find(id);
        if (it == contexts.end()) {
            m.flags = FRS_GONE;
            s.gone_sent = true;
            s.sent = nullptr;
        } else {
            CommitRef k = it->second.current;
            m.sequence = k->sequence;
            ports = k->ports.data();
            count = (uint32_t)k->ports.size();
            m.data.address = k->data;
            m.data.size = (mach_msg_size_t)k->size;
            s.sent = k;
        }
        /* (its port holds a thousand messages, and no more than one batch comes at a time; one
           that's given up is a process that no longer listens, and mustn't hold up the others) */
        if (FRSSendSurfaces(&m, c->notify, ports, count, 100) != KERN_SUCCESS) {
            c->deaf = true;
            break;
        }
    }
    c->waiting = true;
}

static void drop_client(Client *c);

static void
update_all(void)
{
    for (auto &kv : contexts)
        settle(kv.second);
    std::vector<Client *> deaf;
    for (auto &kv : clients) {
        update(kv.second);
        if (kv.second->deaf)
            deaf.push_back(kv.second);
    }
    for (Client *c : deaf)
        drop_client(c);
}

static void
hosts_changed(uint32_t id, int by)
{
    auto it = contexts.find(id);
    if (it == contexts.end())
        return;
    int was = it->second.hosts;
    it->second.hosts += by;
    if (!was == !it->second.hosts)
        return;
    FRSMessage m;
    FRSPrepare(&m, FRS_HOSTED);
    m.context = id;
    m.flags = it->second.hosts > 0;
    tell(it->second.owner, m);
}

static void
pass_fence(mach_port_t fence)
{
    if (!fences.erase(fence))
        return;
    drop_receive(fence);
    for (auto &kv : contexts)
        for (CommitRef &k : kv.second.waiting)
            k->fences.erase(fence);
}

static void
destroy_context(uint32_t id)
{
    std::vector<mach_port_t> mine;
    for (auto &kv : fences)
        if (kv.second.context == id)
            mine.push_back(kv.first);
    for (mach_port_t f : mine)
        pass_fence(f);
    contexts.erase(id);
}

static void
drop_client(Client *c)
{
    /* (out of the table first: nothing more is said to it) */
    clients.erase(c->connection);
    for (uint32_t id : c->contexts)
        destroy_context(id);
    for (auto &kv : c->hosted)
        hosts_changed(kv.first, -1);
    for (auto &kv : c->surfaces)
        mach_port_deallocate(mach_task_self(), kv.second);
    while (!c->ahead.empty())
        forget_ahead(c, c->ahead.begin()->first);
    mach_port_deallocate(mach_task_self(), c->notify);
    drop_receive(c->connection);
    delete c;
}

static void
answer(FRSMessage &to, uint32_t context, uint32_t flags, mach_port_t port, mach_msg_type_name_t disposition)
{
    if (!MACH_PORT_VALID(to.head.msgh_remote_port))
        return;
    FRSMessage m;
    FRSPrepare(&m, FRS_REPLY);
    m.context = context;
    m.flags = flags;
    m.port.name = port;
    m.port.disposition = disposition;
    m.head.msgh_bits = MACH_MSGH_BITS_SET(MACH_MSGH_BITS_REMOTE(to.head.msgh_bits), 0, 0, MACH_MSGH_BITS_COMPLEX);
    m.head.msgh_remote_port = to.head.msgh_remote_port;
    if (mach_msg(&m.head, MACH_SEND_MSG | MACH_SEND_TIMEOUT, sizeof m, 0, MACH_PORT_NULL, 0, MACH_PORT_NULL) != KERN_SUCCESS)
        mach_msg_destroy(&m.head);
    to.head.msgh_remote_port = MACH_PORT_NULL; /* (used) */
}

static bool
owns(Client *c, uint32_t context)
{
    return c->contexts.count(context) != 0;
}

/* A message; what of its rights and memory it keeps, it takes out of it. */
static void
handle(FRSMessage &m, uid_t uid)
{
    if (m.head.msgh_id == FRS_HELLO) {
        if (m.head.msgh_local_port != service || !MACH_PORT_VALID(m.port.name) || !server_admits(uid))
            return;
        Client *c = new Client();
        c->connection = new_port();
        if (!c->connection) {
            delete c;
            return;
        }
        c->notify = m.port.name;
        m.port.name = MACH_PORT_NULL;
        clients[c->connection] = c;
        answer(m, 0, 0, c->connection, MACH_MSG_TYPE_MAKE_SEND);
        return;
    }
    auto from = clients.find(m.head.msgh_local_port);
    if (from == clients.end())
        return;
    Client *c = from->second;
    switch (m.head.msgh_id) {
    case FRS_CREATE_CONTEXT: {
        uint32_t id = 0;
        if (c->contexts.size() < kMaxContexts) {
            do
                id = arc4random();
            while (!id || contexts.count(id));
            contexts[id].owner = c;
            c->contexts.insert(id);
        }
        answer(m, id, 0, MACH_PORT_NULL, MACH_MSG_TYPE_COPY_SEND);
        break;
    }
    case FRS_DESTROY_CONTEXT:
        forget_ahead(c, m.context);
        if (c->contexts.erase(m.context))
            destroy_context(m.context);
        break;
    case FRS_SURFACES: {
        if (!owns(c, m.context))
            break;
        auto it = c->ahead.find(m.context);
        if (it != c->ahead.end() && it->second.first != m.sequence)
            forget_ahead(c, m.context); /* (of a commit that never came) */
        if (c->ahead_count + m.count > kMaxSurfaces)
            break;
        auto &a = c->ahead[m.context];
        a.first = m.sequence;
        take_ports(m, a.second);
        c->ahead_count += m.count;
        break;
    }
    case FRS_COMMIT: {
        if (!owns(c, m.context))
            break;
        auto it = c->ahead.find(m.context);
        if (it != c->ahead.end() && it->second.first != m.sequence) {
            forget_ahead(c, m.context);
            it = c->ahead.end();
        }
        size_t before = it == c->ahead.end() ? 0 : it->second.second.size();
        if (before + m.count != m.surfaces) { /* (some didn't come: its layers would show others') */
            forget_ahead(c, m.context);
            break;
        }
        Context &x = contexts[m.context];
        CommitRef k = std::make_shared<Commit>();
        k->context = m.context;
        k->owner = c->connection;
        k->sequence = m.sequence;
        if (before) {
            k->ports.swap(it->second.second);
            c->ahead_count -= before;
            c->ahead.erase(it);
        }
        take_ports(m, k->ports);
        k->data = m.data.address;
        k->size = m.data.size;
        m.data.address = nullptr;
        m.data.size = 0;
        /* (the right that came with the message goes with it: the fence is whether others are left) */
        if (fences.count(m.port.name))
            k->fences.insert(m.port.name);
        k->deadline = now() + kFenceTimeout;
        x.waiting.push_back(k);
        break;
    }
    case FRS_SUBSCRIBE:
        if (c->hosted.size() < kMaxSubscriptions && !c->hosted.count(m.context)) {
            c->hosted[m.context];
            hosts_changed(m.context, 1);
        }
        break;
    case FRS_UNSUBSCRIBE:
        if (c->hosted.erase(m.context))
            hosts_changed(m.context, -1);
        break;
    case FRS_ACK:
        if (!c->waiting || m.batch != c->batch)
            break;
        c->waiting = false;
        for (auto &kv : c->hosted) {
            Subscription &s = kv.second;
            if (s.gone_sent)
                s.shown = nullptr;
            else if (s.sent)
                s.shown = s.sent;
            s.sent = nullptr;
        }
        break;
    case FRS_CREATE_FENCE: {
        mach_port_t f = owns(c, m.context) ? new_port() : MACH_PORT_NULL;
        if (f)
            fences[f] = {m.context};
        answer(m, m.context, 0, f, f ? MACH_MSG_TYPE_MAKE_SEND : MACH_MSG_TYPE_COPY_SEND);
        break;
    }
    case FRS_INVALIDATE_FENCES: {
        std::vector<mach_port_t> mine;
        for (auto &kv : fences)
            if (owns(c, m.context) && kv.second.context == m.context)
                mine.push_back(kv.first);
        for (mach_port_t f : mine)
            pass_fence(f);
        break;
    }
    case FRS_REGISTER_SURFACE: {
        bool taken = !m.context || !MACH_PORT_VALID(m.port.name) || c->surfaces.size() >= kMaxSurfaces;
        for (auto &kv : clients)
            taken = taken || kv.second->surfaces.count(m.context);
        if (!taken) {
            c->surfaces[m.context] = m.port.name;
            m.port.name = MACH_PORT_NULL;
        }
        answer(m, m.context, !taken, MACH_PORT_NULL, MACH_MSG_TYPE_COPY_SEND);
        break;
    }
    case FRS_UNREGISTER_SURFACE: {
        auto it = c->surfaces.find(m.context);
        if (it != c->surfaces.end()) {
            mach_port_deallocate(mach_task_self(), it->second);
            c->surfaces.erase(it);
        }
        break;
    }
    case FRS_LOOKUP_SURFACE: {
        mach_port_t found = MACH_PORT_NULL;
        for (auto &kv : clients) {
            auto it = kv.second->surfaces.find(m.context);
            if (it != kv.second->surfaces.end())
                found = it->second;
        }
        answer(m, m.context, 0, found, MACH_MSG_TYPE_COPY_SEND);
        break;
    }
    }
}

/* How long to wait for a message: till the next fence gives out, or there may be room again. */
static mach_msg_timeout_t
patience(void)
{
    double until = INFINITY;
    for (auto &kv : contexts)
        if (!kv.second.waiting.empty())
            until = std::min(until, kv.second.waiting.front()->deadline - now());
    for (auto &kv : clients)
        if (!kv.second->late.empty())
            until = std::min(until, 0.02);
    return until == INFINITY ? 0 : (mach_msg_timeout_t)std::max(1.0, until * 1000 + 1);
}

static const mach_msg_option_t kTrailer = MACH_RCV_TRAILER_TYPE(MACH_MSG_TRAILER_FORMAT_0) | MACH_RCV_TRAILER_ELEMENTS(MACH_RCV_TRAILER_AUDIT);

/* The effective user of a message's sender: the kernel's word, after the message. */
static uid_t
sender(const FRSReceived &r)
{
    const mach_msg_audit_trailer_t *t = (const mach_msg_audit_trailer_t *)((const char *)&r + round_msg(r.m.head.msgh_size));
    return t->msgh_trailer_size >= sizeof *t ? t->msgh_audit.val[1] : (uid_t)-1;
}

static void *
serve(void *)
{
    pthread_setname_np("layer contexts");
    for (;;) {
        FRSReceived r;
        mach_msg_timeout_t wait = patience();
        kern_return_t kr = mach_msg(&r.m.head, MACH_RCV_MSG | kTrailer | (wait ? MACH_RCV_TIMEOUT : 0), 0, sizeof r, everything, wait, MACH_PORT_NULL);
        if (kr == KERN_SUCCESS && r.m.head.msgh_id == MACH_NOTIFY_NO_SENDERS) {
            /* (only the kernel's: a client could send one like it, but only about itself or its own fence) */
            mach_port_t p = r.m.head.msgh_local_port;
            auto c = clients.find(p);
            if (c != clients.end())
                drop_client(c->second);
            else
                pass_fence(p);
        } else if (kr == KERN_SUCCESS) {
            if (FRSValid(&r.m))
                handle(r.m, sender(r));
        }
        if (kr == KERN_SUCCESS)
            mach_msg_destroy(&r.m.head); /* what wasn't kept */
        for (auto &kv : clients)
            if (!kv.second->late.empty()) {
                FRSMessage again = kv.second->late.back();
                kv.second->late.pop_back();
                tell(kv.second, again);
            }
        update_all();
    }
    return nullptr;
}

void
contexts_start(const char *socket_path)
{
    char name[128];
    FRSServiceName(name, sizeof name, socket_path);
    kern_return_t kr = bootstrap_check_in(bootstrap_port, name, &service);
    if (kr != KERN_SUCCESS) {
        fprintf(stderr, "finch-windowserver: can't register %s (%s): no process can show another's layers\n", name, bootstrap_strerror(kr));
        return;
    }
    mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_PORT_SET, &everything);
    mach_port_insert_member(mach_task_self(), service, everything);
    pthread_t t;
    if (pthread_create(&t, nullptr, serve, nullptr) == 0)
        pthread_detach(t);
}
