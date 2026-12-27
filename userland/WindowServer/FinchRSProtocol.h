/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * How processes share layer trees and surfaces (docs/design/QUARTZCORE.md, "Showing another
 * process's layers"): Mach messages to finch-windowserver, which keeps every context's last
 * commit and hands it to the processes that host the context. Mach, not the window server's
 * socket, as IOSurfaces are Mach memory objects, and a sandboxed GPU process may look up
 * this service and nothing else of Finch's. Shared by the server (contexts.cpp), QuartzCore
 * (CARemote.m) and IOSurface (surfaces looked up by ID).
 */
#ifndef FINCH_RS_PROTOCOL_H
#define FINCH_RS_PROTOCOL_H

#include <dlfcn.h>
#include <mach/mach.h>
#include <servers/bootstrap.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "FinchWSProtocol.h"

#ifdef __cplusplus
extern "C"
#endif
mach_port_t mach_reply_port(void); /* (a trap the SDK's headers leave out) */

/* The service's name: Core Animation's on macOS, which the sandbox profiles of Chromium's
   and WebKit's GPU processes let them look up. */
#define FRS_SERVICE "com.apple.CARenderServer"

enum {
    FRS_FIRST = 0x46525300, /* 'FRS' */
    /* client -> server: HELLO to the service, the others to the connection it answers with */
    FRS_HELLO = FRS_FIRST,  /* port: where the server sends; the reply's port is the connection */
    FRS_CREATE_CONTEXT,     /* the reply has its ID */
    FRS_DESTROY_CONTEXT,
    FRS_COMMIT,             /* a context's whole tree (data) and the surfaces it shows (ports); port: a fence */
    FRS_SUBSCRIBE,          /* this process hosts the context */
    FRS_UNSUBSCRIBE,
    FRS_ACK,                /* the batch shows, and what it replaced doesn't any more */
    FRS_CREATE_FENCE,       /* the reply's port: commits that carry it show when nobody else holds it */
    FRS_INVALIDATE_FENCES,  /* those the context made */
    FRS_REGISTER_SURFACE,   /* a global IOSurface: its ID (context) and port */
    FRS_UNREGISTER_SURFACE,
    FRS_LOOKUP_SURFACE,     /* the reply's port, if there's one with the ID */
    /* server -> client */
    FRS_REPLY,
    FRS_UPDATE,             /* a hosted context's commit; `remaining` more follow in its batch */
    FRS_RELEASED,           /* nobody shows the context's commit `sequence`, or will */
    FRS_HOSTED,             /* flags: whether another process hosts the context */
    FRS_LAST,
};

/* (FRS_UPDATE's flags) the context is no more: its hosts show nothing */
enum { FRS_GONE = 1 };

/* Every message has this one form: a port, an array of ports and some bytes, any of them empty. */
typedef struct {
    mach_msg_header_t head;
    mach_msg_body_t body;
    mach_msg_port_descriptor_t port;
    mach_msg_ool_ports_descriptor_t ports;
    mach_msg_ool_descriptor_t data;
    uint32_t context;
    uint32_t flags;
    uint64_t sequence;
    uint32_t batch;
    uint32_t remaining;
} FRSMessage;

typedef struct {
    FRSMessage m;
    mach_msg_max_trailer_t trailer;
} FRSReceived;

/* The service for a window server's socket: a server on another than the default socket (a
   test's) has a name of its own. */
static inline void
FRSServiceName(char *name, size_t size, const char *socket)
{
    if (!socket || !strcmp(socket, FWS_SOCKET_DEFAULT) || !strcmp(socket, "/private" FWS_SOCKET_DEFAULT)) {
        snprintf(name, size, "%s", FRS_SERVICE);
        return;
    }
    uint64_t h = 0xcbf29ce484222325ull; /* FNV-1a */
    for (const char *p = socket; *p; p++)
        h = (h ^ (uint8_t)*p) * 0x100000001b3ull;
    snprintf(name, size, "org.finch.CARenderServer.%016llx", (unsigned long long)h);
}

static inline void
FRSPrepare(FRSMessage *m, uint32_t type)
{
    memset(m, 0, sizeof *m);
    m->head.msgh_id = (mach_msg_id_t)type;
    m->head.msgh_size = sizeof *m;
    m->body.msgh_descriptor_count = 3;
    m->port.type = MACH_MSG_PORT_DESCRIPTOR;
    m->port.disposition = MACH_MSG_TYPE_COPY_SEND;
    m->ports.type = MACH_MSG_OOL_PORTS_DESCRIPTOR;
    m->ports.disposition = MACH_MSG_TYPE_COPY_SEND;
    m->ports.copy = MACH_MSG_VIRTUAL_COPY;
    m->data.type = MACH_MSG_OOL_DESCRIPTOR;
    m->data.copy = MACH_MSG_VIRTUAL_COPY;
}

/* Whether what came is one of these messages (anyone may send to a port they hold). */
static inline int
FRSValid(const FRSMessage *m)
{
    return m->head.msgh_id >= FRS_FIRST && m->head.msgh_id < FRS_LAST && (m->head.msgh_bits & MACH_MSGH_BITS_COMPLEX) &&
           m->head.msgh_size == sizeof *m && m->body.msgh_descriptor_count == 3 && m->port.type == MACH_MSG_PORT_DESCRIPTOR &&
           (m->port.disposition == MACH_MSG_TYPE_MOVE_SEND || !m->port.name) && m->ports.type == MACH_MSG_OOL_PORTS_DESCRIPTOR &&
           (m->ports.disposition == MACH_MSG_TYPE_MOVE_SEND || !m->ports.count) && m->data.type == MACH_MSG_OOL_DESCRIPTOR;
}

/* Sends, waiting no more than a while for room (or not at all). What can't be sent is given up,
   with the rights it carried. */
static inline kern_return_t
FRSSend(FRSMessage *m, mach_port_t to, mach_port_t reply, mach_msg_timeout_t wait)
{
    m->head.msgh_bits = MACH_MSGH_BITS_SET(MACH_MSG_TYPE_COPY_SEND, reply ? MACH_MSG_TYPE_MAKE_SEND_ONCE : 0, 0, MACH_MSGH_BITS_COMPLEX);
    m->head.msgh_remote_port = to;
    m->head.msgh_local_port = reply;
    kern_return_t kr = mach_msg(&m->head, MACH_SEND_MSG | MACH_SEND_TIMEOUT, sizeof *m, 0, MACH_PORT_NULL, wait, MACH_PORT_NULL);
    if (kr == MACH_SEND_TIMED_OUT || kr == MACH_SEND_INVALID_DEST)
        mach_msg_destroy(&m->head); /* (the kernel gives it back, as if received) */
    return kr;
}

/* Sends and waits for the answer: false without one. Its rights and memory are the caller's. */
static inline int
FRSCall(FRSMessage *m, mach_port_t to, FRSReceived *answer)
{
    mach_port_t reply = mach_reply_port();
    int ok = FRSSend(m, to, reply, 2000) == KERN_SUCCESS &&
             mach_msg(&answer->m.head, MACH_RCV_MSG | MACH_RCV_TIMEOUT, 0, sizeof *answer, reply, 5000, MACH_PORT_NULL) == KERN_SUCCESS;
    if (ok && (answer->m.head.msgh_id != FRS_REPLY || !FRSValid(&answer->m))) {
        mach_msg_destroy(&answer->m.head);
        ok = 0;
    }
    mach_port_mod_refs(mach_task_self(), reply, MACH_PORT_RIGHT_RECEIVE, -1);
    return ok;
}

/* The server, or MACH_PORT_NULL. A build of Finch's frameworks run on macOS (its tests) speaks only
   to a server of its own, never to macOS's service of the same name. */
static inline mach_port_t
FRSLookUp(void)
{
    const char *socket = getenv(FWS_SOCKET_ENV);
    char name[128];
    FRSServiceName(name, sizeof name, socket);
    if (!strcmp(name, FRS_SERVICE)) {
        Dl_info me;
        if (!dladdr((const void *)&FRSLookUp, &me) || strncmp(me.dli_fname, "/System/", 8))
            return MACH_PORT_NULL;
    }
    mach_port_t port = MACH_PORT_NULL;
    return bootstrap_look_up(bootstrap_port, name, &port) == KERN_SUCCESS ? port : MACH_PORT_NULL;
}

/* A connection, whose messages come to `notify`; MACH_PORT_NULL if there's no server. */
static inline mach_port_t
FRSConnect(mach_port_t notify)
{
    mach_port_t service = FRSLookUp(), connection = MACH_PORT_NULL;
    if (!MACH_PORT_VALID(service))
        return MACH_PORT_NULL;
    FRSMessage m;
    FRSReceived r;
    FRSPrepare(&m, FRS_HELLO);
    m.port.name = notify;
    m.port.disposition = MACH_MSG_TYPE_MAKE_SEND;
    if (FRSCall(&m, service, &r))
        connection = r.m.port.name;
    mach_port_deallocate(mach_task_self(), service);
    return connection;
}

#endif
