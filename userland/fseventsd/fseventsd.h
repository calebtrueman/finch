/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What finch-fseventsd and its only client, FSEvents (CoreServices/FSEvents/FSEvents.c), say to each other. Requests are
 * XPC pipe routines on the service's port. A stream's events go to a port of the client's as plain Mach messages (struct
 * fsd_message), which the service never waits to send; the next go only when the client has said that it's done with
 * those (FSD_ACK), so a slow client gets fewer, joined ones.
 */
#ifndef FINCH_FSEVENTSD_H
#define FINCH_FSEVENTSD_H

#include <mach/mach.h>
#include <stdint.h>

#define FSD_SERVICE "com.apple.FSEvents"       /* the name macOS's has, which sandbox profiles allow */
#define FSD_ENV "FINCH_FSEVENTSD"              /* another name for it, in the host tests */
#define FSD_MARK "/System/Library/Finch"       /* only where this is does the name above mean Finch's own */

#define FSD_OP "op"
#define FSD_START "start"
#define FSD_STOP "stop"
#define FSD_ACK "ack"                          /* the client has taken the events in */
#define FSD_FLUSH "flush"                      /* "sync": they come in the reply; otherwise on their way as usual */
#define FSD_CURRENT "current"
#define FSD_UUID "uuid"
#define FSD_BEFORE "before"
#define FSD_PURGE "purge"

#define FSD_STREAM "stream"
#define FSD_PORT "port"
#define FSD_PATHS "paths"                      /* real names, without a slash at the end */
#define FSD_GIVEN "given"                      /* those the client gave, for the events about the root itself */
#define FSD_EXCEPT "except"
#define FSD_SINCE "since"
#define FSD_LATENCY "latency"
#define FSD_FLAGS "flags"
#define FSD_DEVICE "device"                    /* only this one's events; 0: all */
#define FSD_SYNC "sync"
#define FSD_DATA "data"                        /* struct fsd_event and its path, over and over */
#define FSD_NUMBER "number"                    /* of the message: they are counted, for a flush */
#define FSD_ID "id"
#define FSD_TIME "time"
#define FSD_ERROR "error"

struct fsd_event {
    uint64_t id;
    uint64_t file;   /* its inode */
    uint32_t flags;  /* kFSEventStreamEventFlag... */
    uint32_t docid;
    uint32_t length; /* of the path that follows, with its 0, rounded up to 8 */
    uint32_t pad;
};

#define FSD_MESSAGE 0x46534576 /* msgh_id */

struct fsd_message {
    mach_msg_header_t header;
    mach_msg_body_t body;
    mach_msg_ool_descriptor_t data; /* events */
    uint64_t number;                /* messages are counted, for a flush */
};

#endif
