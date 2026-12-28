/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* AE.framework's internals (userland/CoreServices/AE). */
#ifndef AE_FINCH_H
#define AE_FINCH_H

#include "../CarbonCore/CarbonCore_Finch.h"
#include <mach/mach.h>

/*
 * A descriptor's dataHandle points at the first field of its store, the
 * master pointer, as a Handle would: for plain data *dataHandle is the
 * bytes. Lists, records and Apple events hold their items (keyword and
 * owned descriptor); an Apple event also holds its attributes. A typeNull
 * descriptor has no store.
 */
enum ae_kind { AE_DATA, AE_LIST, AE_RECORD, AE_EVENT };

struct ae_item {
    AEKeyword key;
    AEDesc desc;
};

struct ae_items {
    long count, cap;
    struct ae_item *v;
};

struct ae_store {
    void *master;  /* must stay first */
    uint32_t magic;
    uint8_t kind;
    Size size;     /* AE_DATA */
    struct ae_items items;  /* AE_LIST, AE_RECORD, AE_EVENT (parameters) */
    struct ae_items attrs;  /* AE_EVENT */
    mach_port_t reply_port; /* AE_EVENT: a reply not sent yet: where it goes (owned) */
};

FINCH_HIDDEN struct ae_store *ae_store(const AEDesc *d);
FINCH_HIDDEN OSErr ae_make_data(DescType type, const void *data, Size size, AEDesc *out);
FINCH_HIDDEN OSErr ae_make_container(DescType type, enum ae_kind kind, AEDesc *out);
FINCH_HIDDEN const void *ae_bytes(const AEDesc *d, Size *size);
FINCH_HIDDEN struct ae_item *ae_find(struct ae_items *items, AEKeyword key);
FINCH_HIDDEN OSErr ae_items_put(struct ae_items *items, AEKeyword key, const AEDesc *d);
FINCH_HIDDEN OSErr ae_items_append(struct ae_items *items, AEKeyword key, const AEDesc *d); /* takes d over */
FINCH_HIDDEN OSErr ae_copy_items(const struct ae_items *from, struct ae_items *to);
FINCH_HIDDEN bool ae_is_container(const AEDesc *d);

/* AECoerce.c */
FINCH_HIDDEN OSErr ae_coerce(const AEDesc *from, DescType to, AEDesc *out);

/* AEEvents.c */
FINCH_HIDDEN SInt32 ae_next_return_id(void);
/* Handles an event that came from elsewhere: dispatches it, sends the reply (if one is
   wanted) unless the handler suspended the event, and disposes of both. The handler's result. */
FINCH_HIDDEN OSErr ae_handle(AppleEvent *event, AppleEvent *reply, bool *suspended);

/* AETransport.c */
FINCH_HIDDEN void ae_listen(void);
/* Sends an event to another process and waits for the reply, as the mode says. */
FINCH_HIDDEN OSStatus ae_send(const AppleEvent *event, AppleEvent *reply, AESendMode mode, long ticks);
/* Sends a reply to where `to`'s port says; content is usually `to` itself. */
FINCH_HIDDEN OSStatus ae_send_reply(AppleEvent *to, const AppleEvent *content);
FINCH_HIDDEN OSStatus ae_permission(const AEAddressDesc *target);
FINCH_HIDDEN bool ae_target_is_self(const AEAddressDesc *target);

/* Attributes of Launch Services' events (AETransport.c; AppKit reads the second). */
enum {
    kFinchAEExtensionsAttr = 'FNsx', /* sandbox extensions for the files, comma-separated */
    kFinchAEActivateAttr = 'FNac',   /* the app is to come to the front */
};
/* _FinchAESendOpen's flags */
enum { kFinchAEOpenLaunches = 1, kFinchAEOpenActivates = 2, kFinchAEOpenPrints = 4, kFinchAEOpenReveals = 8 };

/* Processes.h (ApplicationServices): the process an event is sent from. */
#ifndef kCurrentProcess
#define kCurrentProcess 2
#endif

#endif
