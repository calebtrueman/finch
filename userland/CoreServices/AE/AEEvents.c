/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Event handlers and sending (AppleEvents.h, AEMach.h).
 *
 * An event addressed to this process (kCurrentProcess, its pid, its bundle identifier
 * or URL) is dispatched at once, as macOS does: the pre-dispatch handler if one is
 * installed, then the most specific event handler (class/ID, class/any, any/ID,
 * any/any; application table before system). AESendMessage returns the handler's
 * result, or errAEEventNotHandled; the reply is an 'aevt'/'ansr' event with the
 * request's return ID. Events to and from other processes are AETransport.c's.
 *
 * A handler may suspend its event and answer later (AESuspendTheCurrentEvent and
 * AEResumeTheCurrentEvent, which HIToolbox exports): the event and its reply are then
 * kept until it's resumed.
 */
#include "AE_Finch.h"
#include <pthread.h>
#include <stdatomic.h>
#include <unistd.h>

/* AEInteraction.h's (HIToolbox) */
#define kAEUseStandardDispatch (-1L)
#define kAEDontDisposeOnResume 0x80000000L

struct handler {
    AEEventClass cls;
    AEEventID eid;
    AEEventHandlerUPP proc;
    SRefCon refcon;
};

static struct {
    struct handler *v;
    long count;
} tables[2];

struct special {
    AEKeyword cls;
    AEEventHandlerUPP proc;
};

static struct {
    struct special *v;
    long count;
} specials[2];

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;

SInt32
ae_next_return_id(void)
{
    /* AEReturnID is 16 bits: count through the positive ones, starting somewhere per process */
    static _Atomic SInt32 next;
    SInt32 unset = 0;
    atomic_compare_exchange_strong(&next, &unset, getpid() % 30000 + 1);
    return (SInt32)(atomic_fetch_add(&next, 1) % 32767) + 1;
}

AEEventHandlerUPP (NewAEEventHandlerUPP)(AEEventHandlerProcPtr userRoutine) { return userRoutine; }
void (DisposeAEEventHandlerUPP)(AEEventHandlerUPP userUPP) {}
OSErr (InvokeAEEventHandlerUPP)(const AppleEvent *theAppleEvent, AppleEvent *reply, SRefCon handlerRefcon,
                              AEEventHandlerUPP userUPP)
{
    return userUPP(theAppleEvent, reply, handlerRefcon);
}
AEDisposeExternalUPP (NewAEDisposeExternalUPP)(AEDisposeExternalProcPtr userRoutine) { return userRoutine; }
void (DisposeAEDisposeExternalUPP)(AEDisposeExternalUPP userUPP) {}
void (InvokeAEDisposeExternalUPP)(const void *dataPtr, Size dataLength, SRefCon refcon, AEDisposeExternalUPP userUPP)
{
    userUPP(dataPtr, dataLength, refcon);
}

static struct handler *
find_exact(int sys, AEEventClass cls, AEEventID eid)
{
    for (long i = 0; i < tables[sys].count; i++)
        if (tables[sys].v[i].cls == cls && tables[sys].v[i].eid == eid)
            return &tables[sys].v[i];
    return NULL;
}

OSErr
AEInstallEventHandler(AEEventClass theAEEventClass, AEEventID theAEEventID, AEEventHandlerUPP handler,
                      SRefCon handlerRefcon, Boolean isSysHandler)
{
    if (!handler)
        return paramErr;
    int sys = isSysHandler ? 1 : 0;
    pthread_mutex_lock(&lock);
    struct handler *h = find_exact(sys, theAEEventClass, theAEEventID);
    if (!h) {
        struct handler *v = realloc(tables[sys].v, (tables[sys].count + 1) * sizeof *v);
        if (!v) {
            pthread_mutex_unlock(&lock);
            return memFullErr;
        }
        tables[sys].v = v;
        h = &v[tables[sys].count++];
    }
    *h = (struct handler){theAEEventClass, theAEEventID, handler, handlerRefcon};
    pthread_mutex_unlock(&lock);
    ae_listen(); /* events from other processes come from now on */
    return noErr;
}

OSErr
AERemoveEventHandler(AEEventClass theAEEventClass, AEEventID theAEEventID, AEEventHandlerUPP handler,
                     Boolean isSysHandler)
{
    int sys = isSysHandler ? 1 : 0;
    pthread_mutex_lock(&lock);
    struct handler *h = find_exact(sys, theAEEventClass, theAEEventID);
    OSErr e = errAEHandlerNotFound;
    if (h && (!handler || h->proc == handler)) {
        long i = h - tables[sys].v;
        memmove(h, h + 1, (tables[sys].count - i - 1) * sizeof *h);
        tables[sys].count--;
        e = noErr;
    }
    pthread_mutex_unlock(&lock);
    return e;
}

OSErr
AEGetEventHandler(AEEventClass theAEEventClass, AEEventID theAEEventID, AEEventHandlerUPP *handler,
                  SRefCon *handlerRefcon, Boolean isSysHandler)
{
    pthread_mutex_lock(&lock);
    struct handler *h = find_exact(isSysHandler ? 1 : 0, theAEEventClass, theAEEventID);
    if (h) {
        if (handler)
            *handler = h->proc;
        if (handlerRefcon)
            *handlerRefcon = h->refcon;
    }
    pthread_mutex_unlock(&lock);
    return h ? noErr : errAEHandlerNotFound;
}

static bool
lookup(AEEventClass cls, AEEventID eid, struct handler *out)
{
    AEEventClass c[] = {cls, cls, typeWildCard, typeWildCard};
    AEEventID e[] = {eid, typeWildCard, eid, typeWildCard};
    bool found = false;
    pthread_mutex_lock(&lock);
    for (int sys = 0; sys < 2 && !found; sys++)
        for (int i = 0; i < 4 && !found; i++) {
            struct handler *h = find_exact(sys, c[i], e[i]);
            if (h) {
                *out = *h;
                found = true;
            }
        }
    pthread_mutex_unlock(&lock);
    return found;
}

static struct special *
find_special(int sys, AEKeyword cls)
{
    for (long i = 0; i < specials[sys].count; i++)
        if (specials[sys].v[i].cls == cls)
            return &specials[sys].v[i];
    return NULL;
}

OSErr
AEInstallSpecialHandler(AEKeyword functionClass, AEEventHandlerUPP handler, Boolean isSysHandler)
{
    int sys = isSysHandler ? 1 : 0;
    pthread_mutex_lock(&lock);
    struct special *s = find_special(sys, functionClass);
    if (!s) {
        struct special *v = realloc(specials[sys].v, (specials[sys].count + 1) * sizeof *v);
        if (!v) {
            pthread_mutex_unlock(&lock);
            return memFullErr;
        }
        specials[sys].v = v;
        s = &v[specials[sys].count++];
    }
    *s = (struct special){functionClass, handler};
    pthread_mutex_unlock(&lock);
    return noErr;
}

OSErr
AERemoveSpecialHandler(AEKeyword functionClass, AEEventHandlerUPP handler, Boolean isSysHandler)
{
    int sys = isSysHandler ? 1 : 0;
    pthread_mutex_lock(&lock);
    struct special *s = find_special(sys, functionClass);
    OSErr e = errAEHandlerNotFound;
    if (s && (!handler || s->proc == handler)) {
        long i = s - specials[sys].v;
        memmove(s, s + 1, (specials[sys].count - i - 1) * sizeof *s);
        specials[sys].count--;
        e = noErr;
    }
    pthread_mutex_unlock(&lock);
    return e;
}

OSErr
AEGetSpecialHandler(AEKeyword functionClass, AEEventHandlerUPP *handler, Boolean isSysHandler)
{
    pthread_mutex_lock(&lock);
    struct special *s = find_special(isSysHandler ? 1 : 0, functionClass);
    if (s && handler)
        *handler = s->proc;
    pthread_mutex_unlock(&lock);
    return s ? noErr : errAEHandlerNotFound;
}

OSErr
AEManagerInfo(AEKeyword keyWord, long *result)
{
    if (!result)
        return paramErr;
    switch (keyWord) {
    case keyAEVersion: *result = 0x01518000; return noErr;  /* 1.5.1: the Apple Event Manager's "version" */
    case keyAERecorderCount: *result = 0; return noErr;
    }
    *result = 0;
    return errAEUnknownSendMode;
}

#pragma mark - Dispatch

/* The event being handled on this thread (borrowed), or none. */
static __thread AppleEvent current = {typeNull, NULL};

/* Events their handlers suspended, by their descriptor's storage. */
struct suspended {
    struct suspended *next;
    AEDataStorage key;
    AppleEvent event, reply; /* owned, once the handler has returned */
    bool handling;           /* it hasn't returned yet */
    bool resumed;            /* ... and has resumed the event itself */
};

static struct suspended *suspended;

static struct suspended **
find_suspended(const AppleEvent *event)
{
    struct suspended **p = &suspended;
    while (*p && (*p)->key != event->dataHandle)
        p = &(*p)->next;
    return p;
}

/* Calls this process's handlers for an event. */
static OSErr
dispatch(const AppleEvent *event, AppleEvent *reply)
{
    OSType cls = 0, eid = 0;
    DescType t;
    Size n;
    AEGetAttributePtr(event, keyEventClassAttr, typeType, &t, &cls, 4, &n);
    AEGetAttributePtr(event, keyEventIDAttr, typeType, &t, &eid, 4, &n);
    AppleEvent saved = current;
    current = *event;
    OSErr e = errAEEventNotHandled;
    AEEventHandlerUPP pre = NULL;
    if (AEGetSpecialHandler(keyPreDispatch, &pre, false) && AEGetSpecialHandler(keyPreDispatch, &pre, true))
        pre = NULL;
    if (pre)
        e = pre(event, reply, 0);
    if (e == errAEEventNotHandled) {
        struct handler h;
        if (lookup(cls, eid, &h))
            e = h.proc(event, reply, h.refcon);
    }
    current = saved;
    return e;
}

enum outcome { HANDLED, SUSPENDED, RESUMED };

/* Dispatches an event; if it's left suspended, it and its reply are the list's now. */
static OSErr
run(AppleEvent *event, AppleEvent *reply, enum outcome *how)
{
    OSErr e = dispatch(event, reply);
    *how = HANDLED;
    pthread_mutex_lock(&lock);
    struct suspended **p = find_suspended(event), *s = *p;
    if (s && s->resumed) {
        *how = RESUMED;
        *p = s->next;
        free(s);
    } else if (s) {
        *how = SUSPENDED;
        s->event = *event;
        s->reply = *reply;
        s->handling = false;
    }
    pthread_mutex_unlock(&lock);
    return e;
}

/* Sends a reply with the handler's result in it. */
static void
answer(AppleEvent *to, AppleEvent *content, OSErr result)
{
    struct ae_store *s = ae_store(content);
    if (!s || !ae_store(to) || !ae_store(to)->reply_port)
        return;
    if (result && !ae_find(&s->items, keyErrorNumber)) {
        SInt32 number = result;
        AEPutParamPtr(content, keyErrorNumber, typeSInt32, &number, sizeof number);
    }
    ae_send_reply(to, content);
}

OSErr
ae_handle(AppleEvent *event, AppleEvent *reply, bool *left)
{
    enum outcome how;
    OSErr e = run(event, reply, &how);
    if (left)
        *left = how == SUSPENDED;
    if (how == SUSPENDED)
        return e;
    if (how == HANDLED)
        answer(reply, reply, e);
    AEDisposeDesc(event);
    AEDisposeDesc(reply);
    return e;
}

#pragma mark - Suspending (HIToolbox's AESuspendTheCurrentEvent and the like)

/* (as macOS, these succeed whatever event they're given) */
FINCH_EXPORT OSErr
_FinchAESuspend(const AppleEvent *event)
{
    if (!event)
        return paramErr;
    if (!event->dataHandle || current.dataHandle != event->dataHandle)
        return noErr;
    OSErr e = noErr;
    pthread_mutex_lock(&lock);
    struct suspended **p = find_suspended(event);
    if (!*p) {
        struct suspended *s = calloc(1, sizeof *s);
        if (s) {
            s->key = event->dataHandle;
            s->handling = true;
            s->next = suspended;
            suspended = s;
        } else {
            e = memFullErr;
        }
    }
    pthread_mutex_unlock(&lock);
    if (!e)
        AEInitializeDesc(&current);
    return e;
}

FINCH_EXPORT OSErr
_FinchAEResume(const AppleEvent *event, const AppleEvent *reply, AEEventHandlerUPP dispatcher, SRefCon refcon)
{
    if (!event || !event->dataHandle)
        return paramErr;
    pthread_mutex_lock(&lock);
    struct suspended **p = find_suspended(event), *s = *p;
    bool handling = s && s->handling;
    if (!s || s->resumed) {
        pthread_mutex_unlock(&lock);
        return noErr;
    }
    if (handling)
        s->resumed = true; /* its handler hasn't returned: run() sees to the rest */
    else
        *p = s->next;
    pthread_mutex_unlock(&lock);

    /* The app hands back the descriptors it had, but may have filled in the reply elsewhere. */
    AppleEvent e = handling ? *event : s->event, r = handling && reply ? *reply : s->reply;
    AppleEvent content = reply && ae_store(reply) ? *reply : r;
    OSErr result = noErr;
    enum outcome how = HANDLED;
    bool standard = dispatcher == (AEEventHandlerUPP)kAEUseStandardDispatch;
    if (standard && !handling)
        result = run(&e, &r, &how), content = r;
    else if (standard)
        result = dispatch(&e, &r), content = r;
    else if (dispatcher)
        result = dispatcher(&e, &content, refcon);
    if (how == HANDLED)
        answer(&r, &content, result);
    if (!handling) {
        if (how != SUSPENDED && !(standard && ((long)refcon & kAEDontDisposeOnResume))) {
            AEDisposeDesc(&e);
            AEDisposeDesc(&r);
        }
        free(s);
    }
    if (current.dataHandle == event->dataHandle)
        AEInitializeDesc(&current);
    return noErr;
}

FINCH_EXPORT OSErr
_FinchAEGetCurrent(AppleEvent *event)
{
    if (!event)
        return paramErr;
    *event = current;
    return noErr;
}

FINCH_EXPORT OSErr
_FinchAESetCurrent(const AppleEvent *event)
{
    if (!event)
        return paramErr;
    current = *event;
    return noErr;
}

#pragma mark - Sending

/* To this process: the handler runs now, whatever the mode, on an event of its own (it may
   keep it by suspending it). */
static OSStatus
send_to_self(const AppleEvent *event, AppleEvent *reply)
{
    SInt32 rid = 0, tid = 0;
    DescType t;
    Size n;
    AEGetAttributePtr(event, keyReturnIDAttr, typeSInt32, &t, &rid, 4, &n);
    AEGetAttributePtr(event, keyTransactionIDAttr, typeSInt32, &t, &tid, 4, &n);
    AppleEvent e, r;
    ProcessSerialNumber self = {0, kCurrentProcess};
    AEAddressDesc back;
    ae_make_data(typeProcessSerialNumber, &self, sizeof self, &back);
    OSErr err = AECreateAppleEvent(kCoreEventClass, kAEAnswer, &back, rid, tid, &r);
    AEDisposeDesc(&back);
    if (err)
        return err;
    if ((err = AEDuplicateDesc(event, &e))) {
        AEDisposeDesc(&r);
        return err;
    }
    enum outcome how;
    err = run(&e, &r, &how);
    if (how != HANDLED)
        err = errAETimeout; /* as macOS's: no answer by the time the handler returned */
    if (how == SUSPENDED) {
        if (reply)
            AEDuplicateDesc(&r, reply);
        return err;
    }
    AEDisposeDesc(&e);
    if (reply && how == HANDLED)
        *reply = r;
    else
        AEDisposeDesc(&r);
    return err;
}

OSStatus
AESendMessage(const AppleEvent *event, AppleEvent *reply, AESendMode sendMode, long timeOutInTicks)
{
    if (!event)
        return paramErr;
    if (reply)
        AEInitializeDesc(reply);
    struct ae_store *s = ae_store(event);
    if (!s || s->kind != AE_EVENT)
        return errAENotAppleEvent;
    if (s->reply_port) /* a reply (AEDecodeMessage's) */
        return ae_send_reply((AppleEvent *)event, event);
    struct ae_item *address = ae_find(&s->attrs, keyAddressAttr);
    if (!address || address->desc.descriptorType == typeNull)
        return errAEDescNotFound;
    if (ae_target_is_self(&address->desc))
        return send_to_self(event, reply);
    return ae_send(event, reply, sendMode, timeOutInTicks);
}

/*
 * Finch has no consent to ask for: a process may send an app what the transport lets it (its
 * own user's apps, and from a sandbox those its entitlements name). This says that, and
 * whether the app runs; it never asks the user.
 */
OSStatus
AEDeterminePermissionToAutomateTarget(const AEAddressDesc *target, AEEventClass theAEEventClass, AEEventID theAEEventID,
                                      Boolean askUserIfNeeded)
{
    if (!target)
        return paramErr;
    return ae_target_is_self(target) ? noErr : ae_permission(target);
}

/*
 * The processes of another Mac. macOS 26 keeps the calls and finds none, whatever the URL: each asks fails with paramErr.
 */
struct AERemoteProcessResolver {
    CFRunLoopTimerRef timer;
};

AERemoteProcessResolverRef
AECreateRemoteProcessResolver(CFAllocatorRef allocator, CFURLRef url)
{
    return calloc(1, sizeof(struct AERemoteProcessResolver));
}

void
AEDisposeRemoteProcessResolver(AERemoteProcessResolverRef resolver)
{
    if (resolver && resolver->timer) {
        CFRunLoopTimerInvalidate(resolver->timer);
        CFRelease(resolver->timer);
    }
    free(resolver);
}

CFArrayRef
AERemoteProcessResolverGetProcesses(AERemoteProcessResolverRef resolver, CFStreamError *error)
{
    if (error)
        *error = (CFStreamError){kCFStreamErrorDomainMacOSStatus, paramErr};
    return NULL;
}

void
AERemoteProcessResolverScheduleWithRunLoop(AERemoteProcessResolverRef resolver, CFRunLoopRef loop, CFStringRef mode, AERemoteProcessResolverCallback call,
                                           const AERemoteProcessResolverContext *context)
{
    void *info = context ? context->info : NULL;
    if (resolver->timer)
        return;
    resolver->timer = CFRunLoopTimerCreateWithHandler(NULL, CFAbsoluteTimeGetCurrent(), 0, 0, 0, ^(CFRunLoopTimerRef timer) { call(resolver, info); });
    CFRunLoopAddTimer(loop, resolver->timer, mode);
}
