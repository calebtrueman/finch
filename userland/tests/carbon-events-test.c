/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * HIToolbox's event loops, queues and timers, Carbon events made from Quartz's, and
 * secure event input. Run with Apple's and Finch's and compare.
 */
#include <Carbon/Carbon.h>
#include <dlfcn.h>
#include <pthread.h>
#include <stdio.h>

static EventRef make(UInt32 class, UInt32 kind, EventTime when)
{
	EventRef e = NULL;
	CreateEvent(NULL, class, kind, when, kEventAttributeNone, &e);
	return e;
}

static const char *four(OSType t)
{
	static char s[8][5];
	static int n;
	char *p = s[n++ & 7];
	for (int i = 0; i < 4; i++) p[i] = (char)(t >> (24 - 8 * i));
	return p;
}

/* (the window server's events, if there are any, aren't this test's) */
static Boolean count_ours(EventRef e, void *data) { *(int *)data += GetEventClass(e) == 'fnch'; return false; }

static void queue_state(const char *what)
{
	int ours = 0;

	FindSpecificEventInQueue(GetCurrentEventQueue(), count_ours, &ours);
	printf("  %s: %d events, counted %d\n", what, ours, GetNumEventsInQueue(GetCurrentEventQueue()) >= (ItemCount)ours);
}

static Boolean is_kind(EventRef e, void *data) { return GetEventKind(e) == *(UInt32 *)data; }

static void queues(void)
{
	EventQueueRef q = GetCurrentEventQueue();
	EventTypeSpec all[] = { { 'fnch', 1 }, { 'fnch', 2 }, { 'fnch', 3 }, { 'fnch', 4 } }, two = { 'fnch', 2 };
	EventRef a = make('fnch', 1, 5), b = make('fnch', 2, 4), c = make('fnch', 3, 3), d = make('fnch', 4, 2), e = NULL;

	puts("== queues");
	printf("main is current: %d\n", q == GetMainEventQueue());
	FlushEventQueue(q);
	queue_state("flushed");
	printf("post: %d %d %d %d\n", (int)PostEventToQueue(q, a, kEventPriorityStandard), (int)PostEventToQueue(q, b, kEventPriorityLow),
	    (int)PostEventToQueue(q, c, kEventPriorityHigh), (int)PostEventToQueue(q, d, kEventPriorityStandard));
	printf("again: %d, none %d, no queue %d, retained %d, in queue %d\n", (int)PostEventToQueue(q, a, kEventPriorityHigh), (int)PostEventToQueue(q, NULL, 1),
	    (int)PostEventToQueue(NULL, a, 1), (int)GetEventRetainCount(a), IsEventInQueue(q, a));
	queue_state("posted");
	e = AcquireFirstMatchingEventInQueue(q, 4, all, kEventQueueOptionsNone);
	printf("first: %d (retained %d)\n", e ? (int)GetEventKind(e) : -1, e ? (int)GetEventRetainCount(e) : 0);
	if (e) ReleaseEvent(e);
	UInt32 kind = 4;
	e = FindSpecificEventInQueue(q, is_kind, &kind);
	printf("found: %d (retained %d)\n", e ? (int)GetEventKind(e) : -1, e ? (int)GetEventRetainCount(e) : 0);
	kind = 9;
	printf("not found: %d\n", FindSpecificEventInQueue(q, is_kind, &kind) == NULL);
	for (int i = 0; i < 6; i++) {
		OSStatus s;
		e = NULL;
		s = ReceiveNextEvent(i == 0 ? 1 : 4, i == 0 ? &two : all, kEventDurationNoWait, i != 1, &e);
		printf("receive: %d kind %d retained %d\n", (int)s, e ? (int)GetEventKind(e) : -1, e ? (int)GetEventRetainCount(e) : 0);
		if (e && i != 1) ReleaseEvent(e);
	}
	queue_state("received");
	printf("in queue: %d; remove: %d\n", IsEventInQueue(q, a), (int)RemoveEventFromQueue(q, a));
	PostEventToQueue(q, a, kEventPriorityStandard);
	PostEventToQueue(q, b, kEventPriorityStandard);
	PostEventToQueue(q, c, kEventPriorityStandard);
	PostEventToQueue(q, d, kEventPriorityStandard);
	printf("remove: %d, retained %d\n", (int)RemoveEventFromQueue(q, a), (int)GetEventRetainCount(a));
	printf("flush matching: %d\n", (int)FlushEventsMatchingListFromQueue(q, 1, &two));
	queue_state("left");
	kind = 3;
	printf("flush specific: %d\n", (int)FlushSpecificEventsFromQueue(q, is_kind, &kind));
	queue_state("left");
	printf("receive nothing, pull nowhere: %d\n", (int)ReceiveNextEvent(1, &two, 0, true, NULL));
	printf("flush: %d, no queue %d\n", (int)FlushEventQueue(q), (int)FlushEventQueue(NULL));
	queue_state("flushed");
	/* any event at all */
	PostEventToQueue(q, a, kEventPriorityStandard);
	e = NULL;
	printf("any: %d", (int)ReceiveNextEvent(0, NULL, 0, true, &e));
	printf(" kind %d\n", e ? (int)GetEventKind(e) : -1);
	if (e) ReleaseEvent(e);
	e = NULL;
	CFAbsoluteTime t = CFAbsoluteTimeGetCurrent();
	printf("timeout: %d", (int)ReceiveNextEvent(4, all, 0.2, true, &e));
	t = CFAbsoluteTimeGetCurrent() - t;
	printf(" after 0.2 s: %d\n", t > 0.15 && t < 1);
	printf("retained at the end: %d %d %d %d\n", (int)GetEventRetainCount(a), (int)GetEventRetainCount(b), (int)GetEventRetainCount(c), (int)GetEventRetainCount(d));
	ReleaseEvent(a); ReleaseEvent(b); ReleaseEvent(c); ReleaseEvent(d);
}

static int fired;
static EventLoopRef loop;

static void quits(EventLoopTimerRef t, void *data)
{
	(void)t;
	if (++fired == (int)(intptr_t)data) printf("  quit: %d\n", (int)QuitEventLoop(loop));
}

static void posts(EventLoopTimerRef t, void *data)
{
	(void)t;
	PostEventToQueue(data, make('fnch', 7, 0), kEventPriorityStandard);
}

static void *thread(void *main_queue)
{
	EventLoopTimerRef timer = NULL;
	int before = fired;

	printf("thread: own loop %d, own queue %d, own run loop %d\n", GetCurrentEventLoop() != GetMainEventLoop(),
	    GetCurrentEventQueue() != main_queue, GetCFRunLoopFromEventLoop(GetCurrentEventLoop()) == CFRunLoopGetCurrent());
	loop = GetCurrentEventLoop();
	InstallEventLoopTimer(loop, 0.02, 0.02, quits, (void *)(intptr_t)(before + 2), &timer);
	printf("run: %d, fired %d\n", (int)RunCurrentEventLoop(2), fired - before);
	RemoveEventLoopTimer(timer);
	PostEventToQueue(main_queue, make('fnch', 8, 0), kEventPriorityStandard);
	return NULL;
}

static void loops(void)
{
	EventLoopTimerRef timer = NULL, once = NULL;
	CFAbsoluteTime t;
	EventRef e = NULL;
	pthread_t other;

	puts("== loops");
	loop = GetCurrentEventLoop();
	printf("main is current: %d, run loop %d, none %d\n", loop == GetMainEventLoop(), GetCFRunLoopFromEventLoop(loop) == CFRunLoopGetMain(),
	    GetCFRunLoopFromEventLoop(NULL) == NULL);
	t = CFAbsoluteTimeGetCurrent();
	printf("run: %d", (int)RunCurrentEventLoop(0.1));
	t = CFAbsoluteTimeGetCurrent() - t;
	printf(" after 0.1 s: %d\n", t > 0.05 && t < 1);
	printf("timer: %d\n", (int)InstallEventLoopTimer(loop, 0.02, 0.02, quits, (void *)3, &timer));
	printf("run: %d, fired %d\n", (int)RunCurrentEventLoop(2), fired);
	fired = 0;
	printf("later: %d\n", (int)SetEventLoopTimerNextFireTime(timer, 0.3));
	RunCurrentEventLoop(0.1);
	printf("  fired %d\n", fired);
	printf("remove: %d\n", (int)RemoveEventLoopTimer(timer));
	RunCurrentEventLoop(0.1);
	printf("  fired %d\n", fired);
	printf("once: %d\n", (int)InstallEventLoopTimer(loop, 0.01, 0, quits, (void *)99, &once));
	RunCurrentEventLoop(0.15);
	printf("  fired %d; again: %d\n", fired, (int)SetEventLoopTimerNextFireTime(once, 0.01));
	RunCurrentEventLoop(0.1);
	printf("  fired %d; remove %d\n", fired, (int)RemoveEventLoopTimer(once));
	printf("never: %d", (int)InstallEventLoopTimer(loop, kEventDurationForever, 0, quits, (void *)99, &once));
	RunCurrentEventLoop(0.05);
	printf(" fired %d; now: %d", fired, (int)SetEventLoopTimerNextFireTime(once, 0));
	RunCurrentEventLoop(0.05);
	printf(" fired %d; remove %d\n", fired, (int)RemoveEventLoopTimer(once));
	/* quitting before running */
	printf("quit first: %d", (int)QuitEventLoop(loop));
	printf(", then run: %d", (int)RunCurrentEventLoop(0.05));
	printf(", again: %d\n", (int)RunCurrentEventLoop(0.05));
	/* an event ends the wait */
	EventTypeSpec types[] = { { 'fnch', 7 }, { 'fnch', 8 } };
	InstallEventLoopTimer(loop, 0.02, 0, posts, GetMainEventQueue(), &once);
	printf("wait: %d", (int)ReceiveNextEvent(2, types, 5, true, &e));
	printf(" kind %d\n", e ? (int)GetEventKind(e) : -1);
	RemoveEventLoopTimer(once);
	if (e) ReleaseEvent(e);
	e = NULL;
	pthread_create(&other, NULL, thread, GetMainEventQueue());
	printf("wait for the thread: %d", (int)ReceiveNextEvent(2, types, 5, true, &e));
	pthread_join(other, NULL);
	printf(" kind %d\n", e ? (int)GetEventKind(e) : -1);
	if (e) ReleaseEvent(e);
}

static void show(const char *name, CGEventRef cg)
{
	EventRef e = NULL;
	OSStatus s = cg ? CreateEventWithCGEvent(NULL, cg, kEventAttributeNone, &e) : -1;
	CGEventRef back;

	printf("%s: %d", name, (int)s);
	if (e == NULL) { puts(""); return; }
	printf(" %s %d time %d", four(GetEventClass(e)), (int)GetEventKind(e), GetEventTime(e) > 0);
	static const struct { EventParamName name; EventParamType type; } params[] = {
		{ kEventParamKeyCode, typeUInt32 }, { kEventParamKeyUnicodes, typeUnicodeText },
		{ kEventParamKeyModifiers, typeUInt32 }, { kEventParamMouseButton, typeMouseButton }, { kEventParamClickCount, typeUInt32 },
		{ kEventParamMouseLocation, typeHIPoint }, { kEventParamMouseWheelDelta, typeSInt32 }, { kEventParamMouseWheelAxis, typeMouseWheelAxis },
		{ kEventParamMouseChord, typeUInt32 }, { kEventParamMouseDelta, typeHIPoint },
	};
	for (size_t i = 0; i < sizeof(params) / sizeof(params[0]); i++) {
		union { UInt32 u; UInt16 h; char c; UniChar w[4]; HIPoint p; SInt32 i; } v;
		ByteCount size = 0;
		memset(&v, 0, sizeof(v));
		if (GetEventParameter(e, params[i].name, params[i].type, NULL, sizeof(v), &size, &v)) continue;
		printf(" %s", four(params[i].name));
		if (params[i].type == typeHIPoint) printf("=(%g,%g)", v.p.x, v.p.y);
		else if (size == 1) printf("=%d", v.c);
		else if (size == 2) printf("=%d", v.h);
		else printf("=%d", (int)v.i);
	}
	back = CopyEventCGEvent(e);
	printf("; back type %d same %d\n", back ? (int)CGEventGetType(back) : -1, back == cg);
	if (back) CFRelease(back);
	ReleaseEvent(e);
}

static void quartz(void)
{
	CGEventRef e;
	EventRef plain = make('fnch', 1, 0);

	puts("== Quartz events");
	e = CGEventCreateKeyboardEvent(NULL, 0, true); CGEventSetFlags(e, 0); show("key down", e); CFRelease(e);
	e = CGEventCreateKeyboardEvent(NULL, 0, false); CGEventSetFlags(e, kCGEventFlagMaskShift); show("shift key up", e); CFRelease(e);
	e = CGEventCreateKeyboardEvent(NULL, 8, true); CGEventSetFlags(e, kCGEventFlagMaskCommand); show("command c", e); CFRelease(e);
	e = CGEventCreateKeyboardEvent(NULL, 0, true); CGEventSetFlags(e, 0); CGEventSetIntegerValueField(e, kCGKeyboardEventAutorepeat, 1); show("repeat", e); CFRelease(e);
	e = CGEventCreateKeyboardEvent(NULL, 56, true); CGEventSetType(e, kCGEventFlagsChanged); CGEventSetFlags(e, kCGEventFlagMaskShift); show("flags", e); CFRelease(e);
	e = CGEventCreateMouseEvent(NULL, kCGEventLeftMouseDown, CGPointMake(10, 20), kCGMouseButtonLeft); CGEventSetFlags(e, 0); CGEventSetIntegerValueField(e, kCGMouseEventClickState, 2); show("mouse down", e); CFRelease(e);
	e = CGEventCreateMouseEvent(NULL, kCGEventRightMouseUp, CGPointMake(10, 20), kCGMouseButtonRight); CGEventSetFlags(e, 0); show("right up", e); CFRelease(e);
	e = CGEventCreateMouseEvent(NULL, kCGEventOtherMouseDown, CGPointMake(10, 20), 3); CGEventSetFlags(e, 0); show("fourth down", e); CFRelease(e);
	e = CGEventCreateMouseEvent(NULL, kCGEventMouseMoved, CGPointMake(1, 2), 0); CGEventSetFlags(e, 0); show("moved", e); CFRelease(e);
	e = CGEventCreateMouseEvent(NULL, kCGEventLeftMouseDragged, CGPointMake(3, 4), 0); CGEventSetFlags(e, 0); show("dragged", e); CFRelease(e);
	e = CGEventCreateScrollWheelEvent(NULL, kCGScrollEventUnitLine, 1, 3); CGEventSetFlags(e, 0); CGEventSetLocation(e, CGPointMake(5, 6)); show("wheel", e); CFRelease(e);
	e = CGEventCreateScrollWheelEvent(NULL, kCGScrollEventUnitLine, 2, 0, -2); CGEventSetFlags(e, 0); CGEventSetLocation(e, CGPointMake(5, 6)); show("sideways", e); CFRelease(e);
	e = CGEventCreateScrollWheelEvent(NULL, kCGScrollEventUnitPixel, 1, 25); CGEventSetFlags(e, 0); CGEventSetLocation(e, CGPointMake(5, 6)); show("pixels", e); CFRelease(e);
	e = CGEventCreateMouseEvent(NULL, kCGEventMouseMoved, CGPointMake(1, 2), 0); CGEventSetFlags(e, kCGEventFlagMaskControl | kCGEventFlagMaskAlternate); CGEventSetIntegerValueField(e, kCGMouseEventDeltaX, 7); CGEventSetIntegerValueField(e, kCGMouseEventDeltaY, -8); show("moved by", e); CFRelease(e);
	e = CGEventCreate(NULL); CGEventSetFlags(e, 0); show("null", e); CFRelease(e);
	e = CGEventCreate(NULL); CGEventSetType(e, kCGEventTabletPointer); show("tablet", e); CFRelease(e);
	e = CGEventCreate(NULL); CGEventSetType(e, 14); show("system", e); CFRelease(e);
	printf("none: %d; a plain event's: %d\n", (int)CreateEventWithCGEvent(NULL, NULL, 0, &plain), CopyEventCGEvent(plain) == NULL);
}

static EventRef handled;

static OSStatus handler(EventHandlerCallRef call, EventRef e, void *data)
{
	(void)call, (void)data;
	printf("  handled: current %d, retained %d\n", GetCurrentEvent() == e, (int)GetEventRetainCount(e));
	handled = e;
	return noErr;
}

static void others(void)
{
	EventTypeSpec type = { 'fnch', 1 };
	EventRef e = make('fnch', 1, 0), copy = NULL;
	EventHandlerRef h = NULL;
	HIPoint p = { -1, -1 };
	EventRef keyed = NULL;
	CGEventRef cg = CGEventCreateKeyboardEvent(NULL, 0, true), back;

	puts("== others");
	InstallEventHandler(GetApplicationEventTarget(), handler, 1, &type, NULL, &h);
	printf("send: %d\n", (int)SendEventToEventTarget(e, GetApplicationEventTarget()));
	printf("dispatch: %d\n", (int)SendEventToEventTarget(e, GetEventDispatcherTarget()));
	PostEventToQueue(GetCurrentEventQueue(), e, kEventPriorityStandard);
	printf("run doesn't dispatch: %d", (int)RunCurrentEventLoop(0.05));
	printf(", in queue %d\n", IsEventInQueue(GetCurrentEventQueue(), e));
	FlushEventQueue(GetCurrentEventQueue());
	RemoveEventHandler(h);
	HIGetMousePosition(kHICoordSpace72DPIGlobal, NULL, &p);
	printf("mouse: %d\n", p.x >= 0 || p.y >= 0);
	CreateEventWithCGEvent(NULL, cg, 0, &keyed);
	copy = CopyEvent(keyed);
	back = CopyEventCGEvent(copy);
	printf("copy: %d, its Quartz event %d\n", copy != NULL, back != NULL);
	printf("quit from a wait: %d", (int)QuitEventLoop(GetCurrentEventLoop()));
	copy = NULL;
	printf(", %d", (int)ReceiveNextEvent(1, &type, 0.05, true, &copy));
	printf(", %d\n", (int)ReceiveNextEvent(1, &type, 0.05, true, &copy));
	printf("run: %d\n", (int)RunCurrentEventLoop(0));
}

static void secure(void)
{
	puts("== secure input");
	printf("disable first: %d\n", (int)DisableSecureEventInput());
	printf("enable: %d, on %d\n", (int)EnableSecureEventInput(), IsSecureEventInputEnabled());
	printf("enable: %d, on %d\n", (int)EnableSecureEventInput(), IsSecureEventInputEnabled());
	printf("disable: %d, on %d\n", (int)DisableSecureEventInput(), IsSecureEventInputEnabled());
	printf("disable: %d\n", (int)DisableSecureEventInput());
	printf("disable: %d\n", (int)DisableSecureEventInput());
}

int main(void)
{
	Dl_info info;

	setvbuf(stdout, NULL, _IONBF, 0);
	dladdr((void *)CreateEvent, &info);
	printf("%s\n", info.dli_fname);
	queues();
	loops();
	quartz();
	others();
	secure();
	printf("current event: %d\n", GetCurrentEvent() == NULL);
	return 0;
}
