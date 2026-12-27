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
void FinchAppleEventDispose(void *event) { _FinchAEDisposeIncoming(event); }

OSStatus
AEProcessEvent(EventRef inEvent)
{
    if (!inEvent || GetEventClass(inEvent) != kEventClassAppleEvent || GetEventKind(inEvent) != kEventAppleEvent)
        return paramErr;
    struct incoming *event = FinchEventTakeAppleEvent(inEvent);
    return event ? _FinchAEProcessIncoming(event) : eventParameterNotFoundErr; /* (it's been processed) */
}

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
