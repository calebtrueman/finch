/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * HIToolbox's event loops, event queues and timers (CarbonEventsCore.h), and Carbon events
 * made from Quartz's. Each thread has a loop, which is its run loop, and a queue. A queue
 * hands out its events by priority, and in the order posted within one.
 *
 * AppKit takes the window server's events, so the main queue only has what is posted to it.
 */
#include "CarbonEvents_Finch.h"
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>

#define NEVER 1e10 /* seconds */

/* --- loops and queues --- */

typedef struct Entry {
    struct Entry *next;
    EventRef event;
    EventPriority priority;
} Entry;

struct OpaqueEventQueueRef {
    pthread_mutex_t lock;
    Entry *first;
    struct OpaqueEventLoopRef *loop;
};

struct OpaqueEventLoopRef {
    CFRunLoopRef run_loop;
    CFRunLoopSourceRef wake; /* signalled for a posted event, and for quitting */
    _Atomic bool quit;
    struct OpaqueEventQueueRef queue;
};

static pthread_key_t key;
static pthread_once_t once = PTHREAD_ONCE_INIT;
static struct OpaqueEventLoopRef *main_loop;

static void woken(void *info) {}

static EventLoopRef
make_loop(CFRunLoopRef run_loop)
{
    EventLoopRef l = calloc(1, sizeof *l);
    CFRunLoopSourceContext c = {.info = l, .perform = woken};
    l->run_loop = (CFRunLoopRef)CFRetain(run_loop);
    l->wake = CFRunLoopSourceCreate(NULL, 0, &c);
    CFRunLoopAddSource(run_loop, l->wake, kCFRunLoopCommonModes);
    pthread_mutex_init(&l->queue.lock, NULL);
    l->queue.loop = l;
    return l;
}

static void
free_loop(void *p)
{
    EventLoopRef l = p;
    FlushEventQueue(&l->queue);
    CFRunLoopSourceInvalidate(l->wake);
    CFRelease(l->wake);
    CFRelease(l->run_loop);
    pthread_mutex_destroy(&l->queue.lock);
    free(l);
}

static void
start(void)
{
    pthread_key_create(&key, free_loop);
    main_loop = make_loop(CFRunLoopGetMain());
}

EventLoopRef
GetMainEventLoop(void)
{
    pthread_once(&once, start);
    return main_loop;
}

EventLoopRef
GetCurrentEventLoop(void)
{
    EventLoopRef l = GetMainEventLoop();
    if (pthread_main_np())
        return l;
    l = pthread_getspecific(key);
    if (!l) {
        l = make_loop(CFRunLoopGetCurrent());
        pthread_setspecific(key, l);
    }
    return l;
}

EventQueueRef GetMainEventQueue(void) { return &GetMainEventLoop()->queue; }
EventQueueRef GetCurrentEventQueue(void) { return &GetCurrentEventLoop()->queue; }
CFTypeRef GetCFRunLoopFromEventLoop(EventLoopRef inEventLoop) { return inEventLoop ? inEventLoop->run_loop : NULL; }

static void
wake(EventLoopRef l)
{
    CFRunLoopSourceSignal(l->wake);
    CFRunLoopWakeUp(l->run_loop);
}

OSStatus
QuitEventLoop(EventLoopRef inEventLoop)
{
    if (!inEventLoop)
        return paramErr;
    inEventLoop->quit = true;
    wake(inEventLoop);
    return noErr;
}

/* Runs the loop once, for `left` seconds at most. */
static void
turn(CFTimeInterval left)
{
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, left > 0 ? left : 0, true);
}

static CFAbsoluteTime
deadline(EventTimeout timeout)
{
    return CFAbsoluteTimeGetCurrent() + (timeout < 0 ? NEVER : timeout);
}

OSStatus
RunCurrentEventLoop(EventTimeout inTimeout)
{
    EventLoopRef l = GetCurrentEventLoop();
    CFAbsoluteTime end = deadline(inTimeout);
    for (;;) {
        if (atomic_exchange(&l->quit, false))
            return eventLoopQuitErr;
        CFTimeInterval left = end - CFAbsoluteTimeGetCurrent();
        turn(left);
        if (left <= 0)
            return atomic_exchange(&l->quit, false) ? eventLoopQuitErr : eventLoopTimedOutErr;
    }
}

/* --- queues --- */

OSStatus
PostEventToQueue(EventQueueRef inQueue, EventRef inEvent, EventPriority inPriority)
{
    if (!inQueue || !inEvent)
        return paramErr;
    Entry *n = calloc(1, sizeof *n);
    if (!n)
        return memFullErr;
    pthread_mutex_lock(&inQueue->lock);
    if (FinchEventGetQueue(inEvent)) {
        pthread_mutex_unlock(&inQueue->lock);
        free(n);
        return eventAlreadyPostedErr;
    }
    n->event = RetainEvent(inEvent);
    n->priority = inPriority;
    Entry **p = &inQueue->first;
    while (*p && (*p)->priority >= inPriority)
        p = &(*p)->next;
    n->next = *p;
    *p = n;
    FinchEventSetQueue(inEvent, inQueue);
    pthread_mutex_unlock(&inQueue->lock);
    wake(inQueue->loop);
    return noErr;
}

static Boolean
matches(EventRef e, ItemCount count, const EventTypeSpec *list)
{
    if (!count || !list)
        return true;
    for (ItemCount i = 0; i < count; i++)
        if (list[i].eventClass == GetEventClass(e) && list[i].eventKind == GetEventKind(e))
            return true;
    return false;
}

/* Takes an entry out; its event is the caller's. With the queue locked. */
static EventRef
take(Entry **p)
{
    Entry *n = *p;
    EventRef e = n->event;
    *p = n->next;
    free(n);
    FinchEventSetQueue(e, NULL);
    return e;
}

/* The first event that matches: retained and left there, or taken. */
static EventRef
first_match(EventQueueRef q, ItemCount count, const EventTypeSpec *list, Boolean pull)
{
    EventRef e = NULL;
    pthread_mutex_lock(&q->lock);
    for (Entry **p = &q->first; *p; p = &(*p)->next)
        if (matches((*p)->event, count, list)) {
            e = pull ? take(p) : (*p)->event;
            break;
        }
    pthread_mutex_unlock(&q->lock);
    return e;
}

static OSStatus
receive(EventLoopRef l, ItemCount inNumTypes, const EventTypeSpec *inList, EventTimeout inTimeout, Boolean inPullEvent, EventRef *outEvent)
{
    CFAbsoluteTime end = deadline(inTimeout);
    *outEvent = NULL;
    for (;;) {
        /* (an event left in the queue isn't retained for the caller) */
        EventRef e = first_match(&l->queue, inNumTypes, inList, inPullEvent);
        if (e) {
            *outEvent = e;
            return noErr;
        }
        if (atomic_exchange(&l->quit, false))
            return eventLoopQuitErr;
        CFTimeInterval left = end - CFAbsoluteTimeGetCurrent();
        turn(left);
        if (left <= 0) {
            *outEvent = first_match(&l->queue, inNumTypes, inList, inPullEvent);
            return *outEvent ? noErr : atomic_exchange(&l->quit, false) ? eventLoopQuitErr : eventLoopTimedOutErr;
        }
    }
}

OSStatus
ReceiveNextEvent(ItemCount inNumTypes, const EventTypeSpec *inList, EventTimeout inTimeout, Boolean inPullEvent, EventRef *outEvent)
{
    if (!outEvent)
        return paramErr;
    EventLoopRef l = GetCurrentEventLoop();
    /* Apple events come to the queue while the main thread waits for them here. */
    Boolean any = !inNumTypes || !inList, asked = false;
    for (ItemCount i = 0; !any && i < inNumTypes; i++)
        asked |= inList[i].eventClass == kEventClassAppleEvent && inList[i].eventKind == kEventAppleEvent;
    Boolean apple = l == main_loop && pthread_main_np() && (any || asked);
    if (apple)
        FinchAppleEventsBeginWait(asked);
    OSStatus status = receive(l, inNumTypes, inList, inTimeout, inPullEvent, outEvent);
    if (apple)
        FinchAppleEventsEndWait();
    return status;
}

EventRef
AcquireFirstMatchingEventInQueue(EventQueueRef inQueue, ItemCount inNumTypes, const EventTypeSpec *inList, OptionBits inOptions)
{
    EventRef e = NULL;
    if (!inQueue)
        return NULL;
    pthread_mutex_lock(&inQueue->lock);
    for (Entry *n = inQueue->first; n && !e; n = n->next)
        if (matches(n->event, inNumTypes, inList))
            e = RetainEvent(n->event);
    pthread_mutex_unlock(&inQueue->lock);
    return e;
}

EventRef
FindSpecificEventInQueue(EventQueueRef inQueue, EventComparatorUPP inComparator, void *inCompareData)
{
    EventRef e = NULL;
    if (!inQueue || !inComparator)
        return NULL;
    pthread_mutex_lock(&inQueue->lock);
    for (Entry *n = inQueue->first; n && !e; n = n->next)
        if (inComparator(n->event, inCompareData))
            e = n->event;
    pthread_mutex_unlock(&inQueue->lock);
    return e;
}

/* Drops the events a list or a comparison picks. */
static OSStatus
flush(EventQueueRef q, ItemCount count, const EventTypeSpec *list, EventComparatorUPP compare, void *data)
{
    if (!q)
        return paramErr;
    Entry *dropped = NULL;
    pthread_mutex_lock(&q->lock);
    for (Entry **p = &q->first; *p;) {
        if (compare ? !compare((*p)->event, data) : !matches((*p)->event, count, list)) {
            p = &(*p)->next;
            continue;
        }
        Entry *n = *p;
        *p = n->next;
        n->next = dropped;
        dropped = n;
        FinchEventSetQueue(n->event, NULL);
    }
    pthread_mutex_unlock(&q->lock);
    while (dropped)
        ReleaseEvent(take(&dropped));
    return noErr;
}

OSStatus FlushEventQueue(EventQueueRef inQueue) { return flush(inQueue, 0, NULL, NULL, NULL); }

OSStatus
FlushEventsMatchingListFromQueue(EventQueueRef inQueue, ItemCount inNumTypes, const EventTypeSpec *inList)
{
    return inNumTypes && inList ? flush(inQueue, inNumTypes, inList, NULL, NULL) : paramErr;
}

OSStatus
FlushSpecificEventsFromQueue(EventQueueRef inQueue, EventComparatorUPP inComparator, void *inCompareData)
{
    return inComparator ? flush(inQueue, 0, NULL, inComparator, inCompareData) : paramErr;
}

ItemCount
GetNumEventsInQueue(EventQueueRef inQueue)
{
    ItemCount count = 0;
    if (!inQueue)
        return 0;
    pthread_mutex_lock(&inQueue->lock);
    for (Entry *n = inQueue->first; n; n = n->next)
        count++;
    pthread_mutex_unlock(&inQueue->lock);
    return count;
}

OSStatus
RemoveEventFromQueue(EventQueueRef inQueue, EventRef inEvent)
{
    if (!inQueue || !inEvent)
        return paramErr;
    EventRef e = NULL;
    pthread_mutex_lock(&inQueue->lock);
    for (Entry **p = &inQueue->first; *p; p = &(*p)->next)
        if ((*p)->event == inEvent) {
            e = take(p);
            break;
        }
    pthread_mutex_unlock(&inQueue->lock);
    if (!e)
        return eventNotInQueueErr;
    ReleaseEvent(e);
    return noErr;
}

Boolean
IsEventInQueue(EventQueueRef inQueue, EventRef inEvent)
{
    return inQueue && inEvent && FinchEventGetQueue(inEvent) == inQueue;
}

EventPriority
FinchEventGetPriority(EventRef e)
{
    EventQueueRef q = FinchEventGetQueue(e);
    EventPriority priority = kEventPriorityStandard;
    if (!q)
        return priority;
    pthread_mutex_lock(&q->lock);
    for (Entry *n = q->first; n; n = n->next)
        if (n->event == e)
            priority = n->priority;
    pthread_mutex_unlock(&q->lock);
    return priority;
}

void
DebugPrintMainEventQueue(void)
{
    EventQueueRef q = GetMainEventQueue();
    unsigned count = 0;
    pthread_mutex_lock(&q->lock);
    Entry *last = NULL;
    for (Entry *n = q->first; n; last = n, n = n->next)
        count++;
    fprintf(stderr, "\nPrinting event queue %p...\nRunLoop: %p\nCount: %u Header: %p Head: %p Tail: %p\n\n", (void *)q, (void *)q->loop->run_loop, count,
           (void *)&q->first, q->first ? (void *)q->first->event : (void *)&q->first, last ? (void *)last->event : (void *)&q->first);
    if (count)
        fprintf(stderr, "EventRef       Event Kind           Time       P Desc\n-------------- -------------------- ---------- - --------------------\n");
    for (Entry *n = q->first; n; n = n->next) {
        char name[64], text[128];
        FinchEventDescribe(n->event, name, sizeof name, text, sizeof text);
        fprintf(stderr, "%p %-20.20s %10.9g %c %s\n", (void *)n->event, name, GetEventTime(n->event), "LSH"[n->priority < 0 || n->priority > 2 ? 1 : n->priority], text);
    }
    pthread_mutex_unlock(&q->lock);
}

/* Whether the event is one of the kinds in a classic event mask. FlushEvents has never flushed the
   others of these kinds (activation, high-level and system events): only keys and the mouse's buttons. */
static Boolean
in_mask(EventRef e, EventMask mask)
{
    static const EventMask keys[] = {0, keyDownMask, autoKeyMask, keyUpMask};
    UInt32 kind = GetEventKind(e);
    EventMouseButton button = 0;
    if (GetEventClass(e) == kEventClassKeyboard)
        return kind <= kEventRawKeyUp && mask & keys[kind];
    if (GetEventClass(e) != kEventClassMouse || (kind != kEventMouseDown && kind != kEventMouseUp))
        return false;
    GetEventParameter(e, kEventParamMouseButton, typeMouseButton, NULL, sizeof button, NULL, &button);
    return (button == kEventMouseButtonPrimary || button == kEventMouseButtonSecondary) && mask & (kind == kEventMouseDown ? mDownMask : mUpMask);
}

void
FlushEvents(EventMask whichMask, EventMask stopMask)
{
    EventQueueRef q = GetMainEventQueue();
    for (;;) {
        EventRef e = NULL;
        pthread_mutex_lock(&q->lock);
        for (Entry **p = &q->first; *p && !in_mask((*p)->event, stopMask); p = &(*p)->next)
            if (in_mask((*p)->event, whichMask)) {
                e = take(p);
                break;
            }
        pthread_mutex_unlock(&q->lock);
        if (!e)
            return;
        ReleaseEvent(e);
    }
}

/* --- timers --- */

struct __EventLoopTimer {
    CFRunLoopTimerRef timer;
    EventLoopTimerUPP proc;
    EventLoopIdleTimerUPP idle_proc;
    void *data;
    EventTimerInterval delay, interval; /* an idle timer's */
    bool idling;
};

/* The timer keeps this until it's invalidated and any call of it has returned. */
static void free_timer(const void *t) { free((void *)t); }

static EventLoopTimerRef
add_timer(EventLoopRef loop, EventTimerInterval delay, EventTimerInterval interval, struct __EventLoopTimer t, CFRunLoopTimerCallBack fired)
{
    EventLoopTimerRef r = malloc(sizeof *r);
    CFRunLoopTimerContext c = {.info = r, .release = free_timer};
    *r = t;
    /* one that fires once can be set to fire again: it repeats, but not for centuries */
    r->timer = CFRunLoopTimerCreate(NULL, CFAbsoluteTimeGetCurrent() + (delay < 0 ? NEVER : delay), interval > 0 ? interval : NEVER, 0, 0, fired, &c);
    CFRunLoopAddTimer(loop->run_loop, r->timer, kCFRunLoopCommonModes);
    return r;
}

static void
timer_fired(CFRunLoopTimerRef timer, void *info)
{
    EventLoopTimerRef t = info;
    t->proc(t, t->data);
}

OSStatus
InstallEventLoopTimer(EventLoopRef inEventLoop, EventTimerInterval inFireDelay, EventTimerInterval inInterval, EventLoopTimerUPP inTimerProc,
                      void *inTimerData, EventLoopTimerRef *outTimer)
{
    if (!inEventLoop || !inTimerProc || !outTimer)
        return paramErr;
    *outTimer = add_timer(inEventLoop, inFireDelay, inInterval, (struct __EventLoopTimer){.proc = inTimerProc, .data = inTimerData}, timer_fired);
    return noErr;
}

static CFTimeInterval
idle_time(void)
{
    return CGEventSourceSecondsSinceLastEventType(kCGEventSourceStateCombinedSessionState, kCGAnyInputEventType);
}

/* Between the times to call it, an idle timer looks for the end of the idleness this often. */
#define IDLE_POLL 0.1

static void
idle_fired(CFRunLoopTimerRef timer, void *info)
{
    EventLoopTimerRef t = info;
    CFTimeInterval idle = idle_time();
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    EventLoopIdleTimerMessage message;
    CFRetain(timer);
    if (idle < t->delay) {
        CFRunLoopTimerSetNextFireDate(timer, now + t->delay - idle);
        if (t->idling) {
            t->idling = false;
            t->idle_proc(t, kEventLoopIdleTimerStopped, t->data);
        }
    } else {
        message = t->idling ? kEventLoopIdleTimerIdling : kEventLoopIdleTimerStarted;
        t->idling = true;
        CFRunLoopTimerSetNextFireDate(timer, now + (t->interval > 0 ? t->interval : IDLE_POLL));
        if (message == kEventLoopIdleTimerStarted || t->interval > 0)
            t->idle_proc(t, message, t->data);
    }
    CFRelease(timer);
}

OSStatus
InstallEventLoopIdleTimer(EventLoopRef inEventLoop, EventTimerInterval inDelay, EventTimerInterval inInterval, EventLoopIdleTimerUPP inTimerProc,
                          void *inTimerData, EventLoopTimerRef *outTimer)
{
    if (!inEventLoop || !inTimerProc || !outTimer || inDelay < 0)
        return paramErr;
    *outTimer = add_timer(inEventLoop, inDelay, IDLE_POLL,
                          (struct __EventLoopTimer){.idle_proc = inTimerProc, .data = inTimerData, .delay = inDelay, .interval = inInterval}, idle_fired);
    return noErr;
}

OSStatus
RemoveEventLoopTimer(EventLoopTimerRef inTimer)
{
    if (!inTimer)
        return paramErr;
    CFRunLoopTimerRef timer = inTimer->timer;
    CFRunLoopTimerInvalidate(timer); /* frees inTimer */
    CFRelease(timer);
    return noErr;
}

OSStatus
SetEventLoopTimerNextFireTime(EventLoopTimerRef inTimer, EventTimerInterval inNextFire)
{
    if (!inTimer)
        return paramErr;
    CFRunLoopTimerSetNextFireDate(inTimer->timer, CFAbsoluteTimeGetCurrent() + (inNextFire < 0 ? NEVER : inNextFire));
    return noErr;
}

#undef NewEventLoopTimerUPP
#undef NewEventLoopIdleTimerUPP
#undef NewEventComparatorUPP
#undef DisposeEventLoopTimerUPP
#undef DisposeEventLoopIdleTimerUPP
#undef DisposeEventComparatorUPP
#undef InvokeEventLoopTimerUPP
#undef InvokeEventLoopIdleTimerUPP
#undef InvokeEventComparatorUPP
EventLoopTimerUPP NewEventLoopTimerUPP(EventLoopTimerProcPtr p) { return p; }
EventLoopIdleTimerUPP NewEventLoopIdleTimerUPP(EventLoopIdleTimerProcPtr p) { return p; }
EventComparatorUPP NewEventComparatorUPP(EventComparatorProcPtr p) { return p; }
void DisposeEventLoopTimerUPP(EventLoopTimerUPP p) {}
void DisposeEventLoopIdleTimerUPP(EventLoopIdleTimerUPP p) {}
void DisposeEventComparatorUPP(EventComparatorUPP p) {}
void InvokeEventLoopTimerUPP(EventLoopTimerRef t, void *data, EventLoopTimerUPP p) { p(t, data); }
void InvokeEventLoopIdleTimerUPP(EventLoopTimerRef t, EventLoopIdleTimerMessage m, void *data, EventLoopIdleTimerUPP p) { p(t, m, data); }
Boolean InvokeEventComparatorUPP(EventRef e, void *data, EventComparatorUPP p) { return p(e, data); }

/* --- events from Quartz's --- */

static _Atomic UInt32 chord; /* the buttons held, as the events converted say: bit 0 the first */

static void
set_u32(EventRef e, EventParamName name, EventParamType type, UInt32 v)
{
    SetEventParameter(e, name, type, sizeof v, &v);
}

static void
key_parameters(EventRef e, CGEventRef cg)
{
    UniChar text[8];
    UniCharCount count = 0;
    char mac;
    CFStringRef s;

    set_u32(e, kEventParamKeyCode, typeUInt32, (UInt32)CGEventGetIntegerValueField(cg, kCGKeyboardEventKeycode));
    set_u32(e, kEventParamKeyboardType, typeUInt32, (UInt32)CGEventGetIntegerValueField(cg, kCGKeyboardEventKeyboardType));
    if (CGEventGetType(cg) == kCGEventFlagsChanged)
        return;
    CGEventKeyboardGetUnicodeString(cg, 8, &count, text);
    if (!count)
        return;
    /* (a raw key's Unicode text is for TSMProcessRawKeyCode to add) */
    s = CFStringCreateWithCharacters(NULL, text, 1);
    if (s && CFStringGetBytes(s, CFRangeMake(0, 1), kCFStringEncodingMacRoman, 0, false, (UInt8 *)&mac, 1, NULL) == 1)
        SetEventParameter(e, kEventParamKeyMacCharCodes, typeChar, 1, &mac);
    if (s)
        CFRelease(s);
}

static void
mouse_parameters(EventRef e, CGEventRef cg, UInt32 kind)
{
    HIPoint at = CGEventGetLocation(cg);
    SetEventParameter(e, kEventParamMouseLocation, typeHIPoint, sizeof at, &at);
    if (kind == kEventMouseWheelMoved) {
        SInt32 delta = (SInt32)CGEventGetIntegerValueField(cg, kCGScrollWheelEventDeltaAxis1);
        EventMouseWheelAxis axis = delta ? kEventMouseWheelAxisY : kEventMouseWheelAxisX;
        if (!delta)
            delta = (SInt32)CGEventGetIntegerValueField(cg, kCGScrollWheelEventDeltaAxis2);
        SetEventParameter(e, kEventParamMouseWheelDelta, typeSInt32, sizeof delta, &delta);
        SetEventParameter(e, kEventParamMouseWheelAxis, typeMouseWheelAxis, sizeof axis, &axis);
        return;
    }
    if (kind == kEventMouseScroll) {
        SInt32 y = (SInt32)CGEventGetIntegerValueField(cg, kCGScrollWheelEventPointDeltaAxis1);
        SInt32 x = (SInt32)CGEventGetIntegerValueField(cg, kCGScrollWheelEventPointDeltaAxis2);
        SetEventParameter(e, kEventParamMouseWheelSmoothVerticalDelta, typeSInt32, sizeof y, &y);
        SetEventParameter(e, kEventParamMouseWheelSmoothHorizontalDelta, typeSInt32, sizeof x, &x);
        return;
    }
    if (kind != kEventMouseMoved) {
        EventMouseButton button = (EventMouseButton)(CGEventGetIntegerValueField(cg, kCGMouseEventButtonNumber) + 1);
        UInt32 bit = 1u << (button - 1);
        if (kind == kEventMouseDown)
            chord |= bit;
        else if (kind == kEventMouseUp)
            chord &= ~bit;
        SetEventParameter(e, kEventParamMouseButton, typeMouseButton, sizeof button, &button);
        set_u32(e, kEventParamClickCount, typeUInt32, (UInt32)CGEventGetIntegerValueField(cg, kCGMouseEventClickState));
        set_u32(e, kEventParamMouseChord, typeUInt32, chord);
    }
    if (kind == kEventMouseMoved || kind == kEventMouseDragged) {
        HIPoint delta = {CGEventGetIntegerValueField(cg, kCGMouseEventDeltaX), CGEventGetIntegerValueField(cg, kCGMouseEventDeltaY)};
        SetEventParameter(e, kEventParamMouseDelta, typeHIPoint, sizeof delta, &delta);
    }
}

OSStatus
CreateEventWithCGEvent(CFAllocatorRef inAllocator, CGEventRef inEvent, EventAttributes inAttributes, EventRef *outEvent)
{
    if (!inEvent || !outEvent)
        return paramErr;
    CGEventType type = CGEventGetType(inEvent);
    OSType cls = kEventClassMouse;
    UInt32 kind;
    switch ((int)type) {
    case kCGEventKeyDown:
        cls = kEventClassKeyboard;
        kind = CGEventGetIntegerValueField(inEvent, kCGKeyboardEventAutorepeat) ? kEventRawKeyRepeat : kEventRawKeyDown;
        break;
    case kCGEventKeyUp: cls = kEventClassKeyboard; kind = kEventRawKeyUp; break;
    case kCGEventFlagsChanged: cls = kEventClassKeyboard; kind = kEventRawKeyModifiersChanged; break;
    case kCGEventLeftMouseDown: case kCGEventRightMouseDown: case kCGEventOtherMouseDown: kind = kEventMouseDown; break;
    case kCGEventLeftMouseUp: case kCGEventRightMouseUp: case kCGEventOtherMouseUp: kind = kEventMouseUp; break;
    case kCGEventLeftMouseDragged: case kCGEventRightMouseDragged: case kCGEventOtherMouseDragged: kind = kEventMouseDragged; break;
    case kCGEventMouseMoved: kind = kEventMouseMoved; break;
    case kCGEventScrollWheel:
        kind = CGEventGetIntegerValueField(inEvent, kCGScrollWheelEventIsContinuous) ? kEventMouseScroll : kEventMouseWheelMoved;
        break;
    case kCGEventTabletPointer: cls = kEventClassTablet; kind = kEventTabletPoint; break;
    case kCGEventTabletProximity: cls = kEventClassTablet; kind = kEventTabletProximity; break;
    default: cls = 'cgs '; kind = type; break; /* Quartz's own, by its number */
    }
    OSStatus status = CreateEvent(inAllocator, cls, kind, CGEventGetTimestamp(inEvent) / 1e9, inAttributes, outEvent);
    if (status)
        return status;
    FinchEventSetCGEvent(*outEvent, inEvent);
    if (cls == kEventClassKeyboard || cls == kEventClassMouse)
        set_u32(*outEvent, kEventParamKeyModifiers, typeUInt32, FinchCarbonModifiers(CGEventGetFlags(inEvent)));
    if (cls == kEventClassKeyboard)
        key_parameters(*outEvent, inEvent);
    else if (cls == kEventClassMouse)
        mouse_parameters(*outEvent, inEvent, kind);
    return noErr;
}

CGEventRef
CopyEventCGEvent(EventRef inEvent)
{
    CGEventRef cg = inEvent ? FinchEventGetCGEvent(inEvent) : NULL;
    return cg ? (CGEventRef)CFRetain(cg) : NULL;
}

/* --- the rest --- */

/* Where the pointer is, in global coordinates (there are no Carbon windows or views to ask about). */
HIPoint *
HIGetMousePosition(HICoordinateSpace inSpace, void *inObject, HIPoint *outPoint)
{
    if (!outPoint)
        return NULL;
    *outPoint = CGPointZero;
    if (inSpace != kHICoordSpace72DPIGlobal && inSpace != kHICoordSpaceScreenPixel)
        return outPoint;
    CGEventRef e = CGEventCreate(NULL);
    if (e) {
        *outPoint = CGEventGetLocation(e);
        CFRelease(e);
    }
    return outPoint;
}

/* The standard handlers are Carbon windows' and menus', which 64-bit apps don't have. */
OSStatus InstallStandardEventHandler(EventTargetRef inTarget) { return inTarget ? noErr : paramErr; }
