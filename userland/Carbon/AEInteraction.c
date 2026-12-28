/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * HIToolbox's part of Apple events (AEInteraction.h). AE receives them and calls their
 * handlers on the main run loop. While ReceiveNextEvent waits on the main thread for
 * kEventAppleEvent (or for anything), HIToolbox takes them instead, and each comes out as a
 * Carbon event for AEProcessEvent to handle.
 *
 * AESend's idle and filter procedures are for the events that arrive while waiting for a
 * reply. Finch's AE waits on its own, so they aren't called; the send is AESendMessage's.
 */
#include "CarbonEvents_Finch.h"
#include <stdlib.h>

/* AE's own (CoreServices/AE/AETransport.c and AEEvents.c) */
struct incoming;
extern void _FinchAETakeOver(bool (*take)(struct incoming *event, AEEventClass cls, AEEventID eid));
extern void _FinchAEStartApplication(void);
extern OSStatus _FinchAEProcessIncoming(struct incoming *event);
extern void _FinchAEDisposeIncoming(struct incoming *event);
extern OSErr _FinchAESuspend(const AppleEvent *event);
extern OSErr _FinchAEResume(const AppleEvent *event, const AppleEvent *reply, AEEventHandlerUPP dispatcher, SRefCon refcon);
extern OSErr _FinchAEGetCurrent(AppleEvent *event);
extern OSErr _FinchAESetCurrent(const AppleEvent *event);

extern OSStatus _FinchAEProcessNext(void);
extern OSErr _FinchAEResetTimer(const AppleEvent *reply);

/* Those that were taken for the event queue and haven't been processed, oldest first (on the main thread). */
static struct Taken {
    struct Taken *next;
    struct incoming *event;
    EventRef in;
} *taken;

static void
forget(struct incoming *event)
{
    for (struct Taken **p = &taken; *p; p = &(*p)->next)
        if ((*p)->event == event) {
            struct Taken *t = *p;
            *p = t->next;
            free(t);
            return;
        }
}

static int waiting; /* ReceiveNextEvent calls on the main thread that would take one */

static bool
take(struct incoming *event, AEEventClass cls, AEEventID eid)
{
    EventRef e;
    if (!waiting || CreateEvent(NULL, kEventClassAppleEvent, kEventAppleEvent, 0, kEventAttributeNone, &e))
        return false;
    SetEventParameter(e, kEventParamAEEventClass, typeType, sizeof cls, &cls);
    SetEventParameter(e, kEventParamAEEventID, typeType, sizeof eid, &eid);
    FinchEventSetAppleEvent(e, event);
    struct Taken **p = &taken, *t = malloc(sizeof *t);
    while (*p)
        p = &(*p)->next;
    *t = (struct Taken){NULL, event, e};
    *p = t;
    PostEventToQueue(GetMainEventQueue(), e, kEventPriorityHigh);
    ReleaseEvent(e);
    return true;
}

/* `asked`: for Apple events by name, as an app does for the one it was opened with. */
void
FinchAppleEventsBeginWait(Boolean asked)
{
    static bool started;
    if (!started) {
        started = true;
        _FinchAETakeOver(take);
    }
    waiting++;
    if (asked)
        _FinchAEStartApplication();
}

void FinchAppleEventsEndWait(void) { waiting--; }

void
FinchAppleEventDispose(void *event)
{
    forget(event);
    _FinchAEDisposeIncoming(event);
}

OSStatus
AEProcessEvent(EventRef inEvent)
{
    if (!inEvent || GetEventClass(inEvent) != kEventClassAppleEvent || GetEventKind(inEvent) != kEventAppleEvent)
        return paramErr;
    struct incoming *event = FinchEventTakeAppleEvent(inEvent);
    if (!event)
        return eventParameterNotFoundErr; /* (it's been processed) */
    forget(event);
    return _FinchAEProcessIncoming(event);
}

/* The classic call: the record says that there is one, and the oldest is processed. */
OSErr
AEProcessAppleEvent(const EventRecord *theEventRecord)
{
    if (!taken)
        return (OSErr)_FinchAEProcessNext();
    struct incoming *event = FinchEventTakeAppleEvent(taken->in);
    forget(event);
    return (OSErr)_FinchAEProcessIncoming(event);
}

OSErr AEResetTimer(const AppleEvent *reply) { return _FinchAEResetTimer(reply); }

OSErr
AESend(const AppleEvent *theAppleEvent, AppleEvent *reply, AESendMode sendMode, AESendPriority sendPriority, SInt32 timeOutInTicks,
       AEIdleUPP idleProc, AEFilterUPP filterProc)
{
    return (OSErr)AESendMessage(theAppleEvent, reply, sendMode, timeOutInTicks);
}

OSErr AESuspendTheCurrentEvent(const AppleEvent *theAppleEvent) { return _FinchAESuspend(theAppleEvent); }

OSErr
AEResumeTheCurrentEvent(const AppleEvent *theAppleEvent, const AppleEvent *reply, AEEventHandlerUPP dispatcher, SRefCon handlerRefcon)
{
    return _FinchAEResume(theAppleEvent, reply, dispatcher, handlerRefcon);
}

OSErr AEGetTheCurrentEvent(AppleEvent *theAppleEvent) { return _FinchAEGetCurrent(theAppleEvent); }
OSErr AESetTheCurrentEvent(const AppleEvent *theAppleEvent) { return _FinchAESetCurrent(theAppleEvent); }

/* --- asking the user while an event is handled --- */

static AEInteractAllowed allowed = kAEInteractWithAll;

OSErr
AEGetInteractionAllowed(AEInteractAllowed *level)
{
    *level = allowed;
    return noErr;
}

OSErr
AESetInteractionAllowed(AEInteractAllowed level)
{
    if ((SInt8)level > kAEInteractWithAll)
        return paramErr;
    allowed = level;
    return noErr;
}

/*
 * Whether the app may ask the user something, and it's in front to do so. An event says whether its
 * sender allows that, and whether the app may come forward by itself; without the last this waits
 * for the user to bring it forward. An app without AppKit's application has nothing to ask with.
 * (Asking for attention in the Dock, or with inNMReq's notification, isn't done on Finch yet.)
 */
OSErr
AEInteractWithUser(SInt32 timeOutInTicks, NMRecPtr nmReqPtr, AEIdleUPP idleProc)
{
    if (!FinchApplicationIsThere())
        return errAENoUserInteraction;
    AppleEvent event = {typeNull, NULL};
    SInt32 mode = kAECanInteract | kAECanSwitchLayer;
    bool self = true;
    _FinchAEGetCurrent(&event);
    if (event.dataHandle) {
        SInt16 source = kAEUnknownSource;
        DescType type;
        Size size;
        AEGetAttributePtr(&event, keyInteractLevelAttr, typeSInt32, &type, &mode, sizeof mode, &size);
        AEGetAttributePtr(&event, keyEventSourceAttr, typeSInt16, &type, &source, sizeof source, &size);
        self = source == kAEDirectCall || source == kAESameProcess;
        if ((mode & 0x30) == kAENeverInteract)
            return errAENoUserInteraction;
        /* (only an event of the user's own programs gets here, so all that aren't its own are local) */
        if (!self && allowed == kAEInteractWithSelf)
            return errAENoUserInteraction;
    }
    if (FinchApplicationIsActive())
        return noErr;
    if (!timeOutInTicks)
        return errAETimeout;
    if (mode & kAECanSwitchLayer) {
        FinchApplicationActivate();
        return noErr;
    }
    CFAbsoluteTime end = CFAbsoluteTimeGetCurrent() + (timeOutInTicks == kAEDefaultTimeout ? 60 : timeOutInTicks == kNoTimeOut ? 1e10 : timeOutInTicks / 60.0);
    while (!FinchApplicationIsActive()) {
        if (CFAbsoluteTimeGetCurrent() >= end)
            return errAETimeout;
        EventRecord null = {.what = nullEvent, .when = TickCount()};
        SInt32 sleep = 0;
        RgnHandle region = NULL;
        if (idleProc && idleProc(&null, &sleep, &region))
            return errAEWaitCanceled;
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.05, true);
    }
    return noErr;
}
