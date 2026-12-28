/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Carbon event targets and handlers, and hot keys. A target (the application's, the event
 * dispatcher's, which passes on to the application's what it doesn't handle, or an HIObject's) has a
 * stack of handlers, each for some event classes and kinds; SendEventToEventTarget calls them
 * newest first until one handles the event, and CallNextEventHandler passes it along. An HIObject's
 * delegates' handlers come before or after its own. Hot keys are registered with the
 * window server, which sends the key to this app whichever app is active; AppKit hands
 * those to FinchHIToolboxHotKey, which sends kEventHotKeyPressed/Released to the hot
 * key's target, as on macOS. Symbolic (system) hot keys: Finch has none yet.
 */
#include "CarbonEvents_Finch.h"
#include <pthread.h>
#include <stdlib.h>
#include <string.h>

void FWSRegisterHotKey(uint32_t id, uint32_t key_code, uint64_t modifiers);
void FWSUnregisterHotKey(uint32_t id);

struct OpaqueEventHandlerRef {
    struct OpaqueEventHandlerRef *next;
    struct OpaqueEventTargetRef *target; /* NULL once it's removed */
    EventHandlerUPP handler;
    void *userData;
    EventTypeSpec *types;
    ItemCount count;
    int refs; /* the target's, and those of the events going through it */
};

struct OpaqueEventTargetRef {
    struct OpaqueEventHandlerRef *handlers; /* newest first */
    HIObjectRef object;                     /* whose it is (it isn't retained); NULL for ours until it's asked for */
    Boolean ends;                           /* what it doesn't handle goes nowhere else */
};

/* An event on its way: the handlers it can go to, in order. NULL is what the object does itself. */
struct Way {
    struct OpaqueEventTargetRef *target;
    struct OpaqueEventHandlerRef **handlers;
    size_t count, capacity;
    size_t reached; /* how far it has gone: what CallNextEventHandler went to isn't gone to again */
};

struct OpaqueEventHandlerCallRef {
    struct Way *way;
    size_t next;
};

static struct OpaqueEventTargetRef application_target;
static struct OpaqueEventTargetRef dispatcher_target; /* what its handlers leave goes to the application's */
static __thread EventRef current; /* the user's event the dispatcher is handling */
static pthread_mutex_t lock = PTHREAD_RECURSIVE_MUTEX_INITIALIZER;

EventTargetRef GetApplicationEventTarget(void) { return &application_target; }
EventTargetRef GetEventDispatcherTarget(void) { return &dispatcher_target; }
EventTargetRef GetUserFocusEventTarget(void) { return &application_target; }
EventTargetRef GetEventMonitorTarget(void) { return &application_target; }

OSStatus
InstallEventHandler(EventTargetRef inTarget, EventHandlerUPP inHandler, ItemCount inNumTypes, const EventTypeSpec *inList,
                    void *inUserData, EventHandlerRef *outRef)
{
    if (!inTarget || !inHandler)
        return paramErr;
    EventHandlerRef h = calloc(1, sizeof *h);
    h->refs = 1;
    h->target = inTarget;
    h->handler = inHandler;
    h->userData = inUserData;
    h->count = inNumTypes;
    if (inNumTypes) {
        h->types = malloc(inNumTypes * sizeof(EventTypeSpec));
        memcpy(h->types, inList, inNumTypes * sizeof(EventTypeSpec));
    }
    pthread_mutex_lock(&lock);
    h->next = inTarget->handlers;
    inTarget->handlers = h;
    pthread_mutex_unlock(&lock);
    if (outRef)
        *outRef = h;
    return noErr;
}

/* With the lock held. */
static void
release(EventHandlerRef h)
{
    if (!h || --h->refs)
        return;
    free(h->types);
    free(h);
}

OSStatus
RemoveEventHandler(EventHandlerRef inHandlerRef)
{
    if (!inHandlerRef)
        return paramErr;
    pthread_mutex_lock(&lock);
    for (EventHandlerRef *p = &inHandlerRef->target->handlers; *p; p = &(*p)->next)
        if (*p == inHandlerRef) {
            *p = inHandlerRef->next;
            break;
        }
    inHandlerRef->target = NULL;
    release(inHandlerRef);
    pthread_mutex_unlock(&lock);
    return noErr;
}

OSStatus
AddEventTypesToHandler(EventHandlerRef inHandlerRef, ItemCount inNumTypes, const EventTypeSpec *inList)
{
    pthread_mutex_lock(&lock);
    inHandlerRef->types = realloc(inHandlerRef->types, (inHandlerRef->count + inNumTypes) * sizeof(EventTypeSpec));
    memcpy(inHandlerRef->types + inHandlerRef->count, inList, inNumTypes * sizeof(EventTypeSpec));
    inHandlerRef->count += inNumTypes;
    pthread_mutex_unlock(&lock);
    return noErr;
}

OSStatus
RemoveEventTypesFromHandler(EventHandlerRef inHandlerRef, ItemCount inNumTypes, const EventTypeSpec *inList)
{
    pthread_mutex_lock(&lock);
    for (ItemCount i = 0; i < inNumTypes; i++)
        for (ItemCount j = 0; j < inHandlerRef->count; j++)
            if (inHandlerRef->types[j].eventClass == inList[i].eventClass && inHandlerRef->types[j].eventKind == inList[i].eventKind) {
                inHandlerRef->types[j] = inHandlerRef->types[--inHandlerRef->count];
                break;
            }
    pthread_mutex_unlock(&lock);
    return noErr;
}

static Boolean
wants(EventHandlerRef h, EventRef e)
{
    OSType cls = GetEventClass(e);
    UInt32 kind = GetEventKind(e);
    for (ItemCount i = 0; i < h->count; i++)
        if (h->types[i].eventClass == cls && h->types[i].eventKind == kind)
            return true;
    return false;
}

static void
add(struct Way *way, EventHandlerRef h)
{
    if (way->count == way->capacity) {
        way->capacity = way->capacity ? way->capacity * 2 : 8;
        way->handlers = realloc(way->handlers, way->capacity * sizeof *way->handlers);
    }
    way->handlers[way->count++] = h;
    if (h)
        h->refs++;
}

static void
add_target(struct Way *way, EventTargetRef target, EventRef e)
{
    for (EventHandlerRef h = target->handlers; h; h = h->next)
        if (wants(h, e))
            add(way, h);
}

static void
add_delegates(struct Way *way, bool after, EventRef e)
{
    CFArrayRef list = way->target->object ? FinchHIObjectGetDelegates(way->target->object, after) : NULL;
    for (CFIndex i = 0; list && i < CFArrayGetCount(list); i++)
        add_target(way, HIObjectGetEventTarget((HIObjectRef)CFArrayGetValueAtIndex(list, i)), e);
}

/* Goes on from the handler at `at` until one handles the event, or (`all`) through them all: the last answer. */
static OSStatus
go(struct Way *way, size_t at, EventRef e, bool all)
{
    OSStatus result = eventNotHandledErr;
    while (at < way->count) {
        EventHandlerRef h = way->handlers[at++];
        way->reached = at;
        OSStatus r = eventNotHandledErr;
        if (!h) {
            r = FinchHIObjectHandleEvent(way->target->object, e);
        } else if (h->target) {
            struct OpaqueEventHandlerCallRef call = {way, at};
            r = h->handler(&call, e, h->userData);
            if (way->reached > at)
                at = way->reached;
        }
        if (r != eventNotHandledErr) {
            result = r;
            if (!all)
                return r;
        }
    }
    /* the application's standard handling of an Apple event */
    if (result == eventNotHandledErr && !way->target->ends && GetEventClass(e) == kEventClassAppleEvent && GetEventKind(e) == kEventAppleEvent) {
        OSStatus r = AEProcessEvent(e);
        return r == errAEEventNotHandled ? eventNotHandledErr : r;
    }
    return result;
}

OSStatus
FinchEventTargetSend(EventTargetRef target, EventRef e, OptionBits options, bool ending)
{
    struct Way way = {.target = target};
    HIObjectRef object = target->object;
    pthread_mutex_lock(&lock);
    if (object)
        add_delegates(&way, false, e);
    add_target(&way, target, e);
    if (object && target->ends)
        add(&way, NULL);
    /* (an object's delegates after it don't hear of its end, as on macOS) */
    if (object && !ending)
        add_delegates(&way, true, e);
    if (target == &dispatcher_target && !(options & kEventTargetDontPropagate))
        add_target(&way, &application_target, e);
    pthread_mutex_unlock(&lock);
    if (object && !ending)
        CFRetain(object);
    FinchEventSetSent(e);
    OSStatus r = go(&way, 0, e, options & kEventTargetSendToAllHandlers);
    pthread_mutex_lock(&lock);
    for (size_t i = 0; i < way.count; i++)
        release(way.handlers[i]);
    pthread_mutex_unlock(&lock);
    free(way.handlers);
    if (object && !ending)
        CFRelease(object);
    return r;
}

EventTargetRef
FinchEventTargetCreate(HIObjectRef object)
{
    EventTargetRef t = calloc(1, sizeof *t);
    t->object = object;
    t->ends = true;
    return t;
}

void
FinchEventTargetDispose(EventTargetRef target)
{
    while (target->handlers)
        RemoveEventHandler(target->handlers);
    free(target);
}

EventHandlerRef FinchEventTargetGetFirstHandler(EventTargetRef target) { return target->handlers; }

/* The application's object, and the dispatcher's (which has no class), are made when they're asked for. */
HIObjectRef
FinchEventTargetGetObject(EventTargetRef target)
{
    pthread_mutex_lock(&lock);
    if (!target->object)
        target->object = FinchHIObjectCreateForTarget(target, target == &application_target ? CFSTR("com.apple.HIApplication") : NULL);
    pthread_mutex_unlock(&lock);
    return target->object;
}

OSStatus
SendEventToEventTargetWithOptions(EventRef inEvent, EventTargetRef inTarget, OptionBits inOptions)
{
    if (!inEvent || !inTarget)
        return paramErr;
    if (inTarget != &dispatcher_target)
        return FinchEventTargetSend(inTarget, inEvent, inOptions, false);
    EventRef outer = current;
    OSType cls = GetEventClass(inEvent);
    if (cls == kEventClassMouse || cls == kEventClassKeyboard || cls == kEventClassTablet)
        current = inEvent;
    OSStatus r = FinchEventTargetSend(inTarget, inEvent, inOptions, false);
    current = outer;
    return r;
}

OSStatus SendEventToEventTarget(EventRef inEvent, EventTargetRef inTarget) { return SendEventToEventTargetWithOptions(inEvent, inTarget, kNilOptions); }
EventRef GetCurrentEvent(void) { return current; }

OSStatus
CallNextEventHandler(EventHandlerCallRef inCallRef, EventRef inEvent)
{
    if (!inCallRef || !inCallRef->way)
        return paramErr;
    return go(inCallRef->way, inCallRef->next, inEvent, false);
}

/* The object the event was sent to, for a delegate's handler as well. */
HIObjectRef HIObjectGetEventHandlerObject(EventHandlerCallRef inCallRef) { return FinchEventTargetGetObject(inCallRef->way->target); }

/* --- hot keys --- */

struct OpaqueEventHotKeyRef {
    struct OpaqueEventHotKeyRef *next;
    uint32_t serial;
    EventHotKeyID hotKeyID;
    EventTargetRef target;
};

static struct OpaqueEventHotKeyRef *hotkeys;
static uint32_t next_serial = 1;

/* Carbon's modifiers as Quartz's flags, which the window server matches. */
static uint64_t
quartz_flags(UInt32 m)
{
    uint64_t f = 0;
    if (m & cmdKey)
        f |= kCGEventFlagMaskCommand;
    if (m & (shiftKey | rightShiftKey))
        f |= kCGEventFlagMaskShift;
    if (m & (optionKey | rightOptionKey))
        f |= kCGEventFlagMaskAlternate;
    if (m & (controlKey | rightControlKey))
        f |= kCGEventFlagMaskControl;
    return f;
}

OSStatus
RegisterEventHotKey(UInt32 inHotKeyCode, UInt32 inHotKeyModifiers, EventHotKeyID inHotKeyID, EventTargetRef inTarget,
                    OptionBits inOptions, EventHotKeyRef *outRef)
{
    if (!outRef)
        return paramErr;
    EventHotKeyRef k = calloc(1, sizeof *k);
    k->hotKeyID = inHotKeyID;
    k->target = inTarget ? inTarget : &application_target;
    pthread_mutex_lock(&lock);
    k->serial = next_serial++;
    k->next = hotkeys;
    hotkeys = k;
    pthread_mutex_unlock(&lock);
    FWSRegisterHotKey(k->serial, inHotKeyCode, quartz_flags(inHotKeyModifiers));
    *outRef = k;
    return noErr;
}

OSStatus
UnregisterEventHotKey(EventHotKeyRef inHotKey)
{
    if (!inHotKey)
        return paramErr;
    pthread_mutex_lock(&lock);
    for (EventHotKeyRef *p = &hotkeys; *p; p = &(*p)->next)
        if (*p == inHotKey) {
            *p = inHotKey->next;
            break;
        }
    pthread_mutex_unlock(&lock);
    FWSUnregisterHotKey(inHotKey->serial);
    free(inHotKey);
    return noErr;
}

/* From AppKit, on the main thread: a hot key the window server sent this app. */
__attribute__((visibility("default"))) void
FinchHIToolboxHotKey(uint32_t serial, bool pressed)
{
    EventHotKeyID id = {0, 0};
    EventTargetRef target = NULL;
    pthread_mutex_lock(&lock);
    for (EventHotKeyRef k = hotkeys; k; k = k->next)
        if (k->serial == serial) {
            id = k->hotKeyID;
            target = k->target;
        }
    pthread_mutex_unlock(&lock);
    if (!target)
        return;
    EventRef e = NULL;
    if (CreateEvent(NULL, kEventClassKeyboard, pressed ? kEventHotKeyPressed : kEventHotKeyReleased, 0, kEventAttributeNone, &e))
        return;
    SetEventParameter(e, kEventParamDirectObject, typeEventHotKeyID, sizeof id, &id);
    SendEventToEventTarget(e, target);
    ReleaseEvent(e);
}

/* System-wide symbolic hot keys (screenshot, Spotlight, ...): none on Finch yet. */
OSStatus
CopySymbolicHotKeys(CFArrayRef *outHotKeyArray)
{
    if (!outHotKeyArray)
        return paramErr;
    *outHotKeyArray = CFArrayCreate(NULL, NULL, 0, &kCFTypeArrayCallBacks);
    return noErr;
}

static UInt32 symbolic_mode_depth;
void *PushSymbolicHotKeyMode(OptionBits inOptions) { symbolic_mode_depth++; return (void *)(uintptr_t)symbolic_mode_depth; }
void PopSymbolicHotKeyMode(void *inToken) { if (symbolic_mode_depth) symbolic_mode_depth--; }
OptionBits GetSymbolicHotKeyMode(void) { return symbolic_mode_depth ? kHIHotKeyModeAllDisabled : 0; }
