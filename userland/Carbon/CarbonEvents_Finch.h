/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Finch's own: what CarbonEvents.c, EventLoop.c and EventTargets.c share. */
#ifndef CARBON_EVENTS_FINCH_H
#define CARBON_EVENTS_FINCH_H

#include <Carbon/Carbon.h>

/* The Quartz event a Carbon event was made from (retained; NULL for none). */
void FinchEventSetCGEvent(EventRef event, CGEventRef cg);
CGEventRef FinchEventGetCGEvent(EventRef event);

/* The queue an event waits in. An event is in one at most. */
EventQueueRef FinchEventGetQueue(EventRef event);
void FinchEventSetQueue(EventRef event, EventQueueRef queue);

/* The Apple event an event of class kEventClassAppleEvent stands for: AE's, the event's to
   dispose of until it's taken to be processed (NULL after that). */
void FinchEventSetAppleEvent(EventRef event, void *apple_event);
void *FinchEventTakeAppleEvent(EventRef event);

/* An event has been sent to a target (for DebugPrintEvent). */
void FinchEventSetSent(EventRef event);

/* EventTargets.c: an HIObject's target, and sending to one. `ending`: the object is going. */
EventTargetRef FinchEventTargetCreate(HIObjectRef object);
void FinchEventTargetDispose(EventTargetRef target);
HIObjectRef FinchEventTargetGetObject(EventTargetRef target);
EventHandlerRef FinchEventTargetGetFirstHandler(EventTargetRef target);
OSStatus FinchEventTargetSend(EventTargetRef target, EventRef event, OptionBits options, bool ending);

/* HIObject.c: what every object does with an event, and its delegates (NULL for none). */
OSStatus FinchHIObjectHandleEvent(HIObjectRef object, EventRef event);
CFArrayRef FinchHIObjectGetDelegates(HIObjectRef object, bool after);
HIObjectRef FinchHIObjectCreateForTarget(EventTargetRef target, CFStringRef identifier);

/* EventLoop.c: what an event was posted with (Standard when it isn't in a queue). */
EventPriority FinchEventGetPriority(EventRef event);

/* CarbonEvents.c: "kEventRawKeyDown" and "keycode 0, ..." */
void FinchEventDescribe(EventRef event, char *name, size_t name_size, char *text, size_t text_size);

/* AEInteraction.c: ReceiveNextEvent waits on the main thread and would take Apple events. */
void FinchAppleEventsBeginWait(Boolean asked);
void FinchAppleEventsEndWait(void);
void FinchAppleEventDispose(void *apple_event);

/* Toolbox.m: AppKit's application, if this process has one. */
Boolean FinchApplicationIsThere(void);
Boolean FinchApplicationIsActive(void);
void FinchApplicationActivate(void);

/* Quartz's modifier flags as Carbon's. */
UInt32 FinchCarbonModifiers(CGEventFlags flags);

/* The keyboard layout the session types with (TextInputSources.c), and one as 'uchr' data (TSM.c). */
#include "../KeyLayouts/KeyLayouts.h"
const FinchKeyLayout *FinchCurrentKeyLayout(void) __attribute__((visibility("hidden")));
CFDataRef FinchCopyKeyLayoutData(const FinchKeyLayout *layout) __attribute__((visibility("hidden")));

#endif
