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

/* Quartz's modifier flags as Carbon's. */
UInt32 FinchCarbonModifiers(CGEventFlags flags);

#endif
