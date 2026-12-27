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

/* AEInteraction.c: ReceiveNextEvent waits on the main thread and would take Apple events. */
void FinchAppleEventsBeginWait(Boolean asked);
void FinchAppleEventsEndWait(void);
void FinchAppleEventDispose(void *apple_event);

/* Quartz's modifier flags as Carbon's. */
UInt32 FinchCarbonModifiers(CGEventFlags flags);

#endif
