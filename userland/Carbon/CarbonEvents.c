/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * HIToolbox's Carbon events (CarbonEventsCore.h): events as Apple's are, a
 * class, a kind, a time (seconds since startup), attributes and named, typed
 * parameters, reference counted. Apps make them to hand to the Carbon calls
 * that still take them (Terminal translates keys through
 * TSMProcessRawKeyCode with one). Loops, queues and timers are in EventLoop.c.
 */
#include "CarbonEvents_Finch.h"
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

typedef struct Param {
    EventParamName name;
    EventParamType type;
    ByteCount size;
    void *data;
} Param;

struct OpaqueEventRef {
    pthread_mutex_t lock;
    ItemCount refs;
    OSType event_class;
    UInt32 kind;
    EventTime when;
    EventAttributes attributes;
    Param *params;
    size_t count, capacity;
    CGEventRef cg;
    _Atomic(EventQueueRef) queue;
    _Atomic(void *) apple_event;
    Boolean sent;
};

void FinchEventSetSent(EventRef event) { event->sent = true; }

void
FinchEventSetCGEvent(EventRef event, CGEventRef cg)
{
    if (cg)
        CFRetain(cg);
    if (event->cg)
        CFRelease(event->cg);
    event->cg = cg;
}

CGEventRef FinchEventGetCGEvent(EventRef event) { return event->cg; }
EventQueueRef FinchEventGetQueue(EventRef event) { return event->queue; }
void FinchEventSetQueue(EventRef event, EventQueueRef queue) { event->queue = queue; }

void FinchEventSetAppleEvent(EventRef event, void *apple_event) { event->apple_event = apple_event; }
void *FinchEventTakeAppleEvent(EventRef event) { return atomic_exchange(&event->apple_event, NULL); }

EventTime
GetCurrentEventTime(void)
{
    return (EventTime)clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e9;
}

/* The modifier keys held now, as Carbon's flags (cmdKey, shiftKey, ...), from Quartz's state. */
UInt32
FinchCarbonModifiers(CGEventFlags f)
{
    UInt32 m = 0;
    if (f & kCGEventFlagMaskCommand)
        m |= cmdKey;
    if (f & kCGEventFlagMaskShift)
        m |= shiftKey;
    if (f & kCGEventFlagMaskAlphaShift)
        m |= alphaLock;
    if (f & kCGEventFlagMaskAlternate)
        m |= optionKey;
    if (f & kCGEventFlagMaskControl)
        m |= controlKey;
    if (f & kCGEventFlagMaskSecondaryFn)
        m |= kEventKeyModifierFnMask;
    if (f & kCGEventFlagMaskNumericPad)
        m |= kEventKeyModifierNumLockMask;
    return m;
}

UInt32
GetCurrentKeyModifiers(void)
{
    return FinchCarbonModifiers(CGEventSourceFlagsState(kCGEventSourceStateHIDSystemState));
}

UInt32
GetCurrentEventKeyModifiers(void)
{
    return FinchCarbonModifiers(CGEventSourceFlagsState(kCGEventSourceStateCombinedSessionState));
}

/* Mouse buttons held: bit 0 the primary button, as Carbon's. */
static UInt32
buttons(CGEventSourceStateID state)
{
    UInt32 b = 0;
    for (CGMouseButton i = 0; i < 32; i++)
        if (CGEventSourceButtonState(state, i))
            b |= 1u << i;
    return b;
}

UInt32 GetCurrentButtonState(void) { return buttons(kCGEventSourceStateHIDSystemState); }
UInt32 GetCurrentEventButtonState(void) { return buttons(kCGEventSourceStateCombinedSessionState); }

/* The 128 virtual-key bits in the classic KeyMap, sampled from the same HID
   state Carbon uses for its current-key queries. */
void
GetKeys(KeyMap theKeys)
{
    KeyMapByteArray bytes = {0};
    for (UInt16 key = 0; key < 128; key++)
        if (CGEventSourceKeyState(kCGEventSourceStateHIDSystemState, key))
            bytes[key >> 3] |= (UInt8)(0x80u >> (key & 7));
    memcpy(theKeys, bytes, sizeof bytes);
}

/* CreateEvent (the header's MacCreateEvent) */
OSStatus
MacCreateEvent(CFAllocatorRef inAllocator, OSType inClassID, UInt32 inKind, EventTime inWhen, EventAttributes inAttributes,
               EventRef *outEvent)
{
    if (!outEvent)
        return paramErr;
    EventRef e = calloc(1, sizeof *e);
    if (!e)
        return memFullErr;
    pthread_mutex_init(&e->lock, NULL);
    e->refs = 1;
    e->event_class = inClassID;
    e->kind = inKind;
    e->when = inWhen ? inWhen : GetCurrentEventTime();
    e->attributes = inAttributes;
    *outEvent = e;
    return noErr;
}

static Param *
find(EventRef e, EventParamName name)
{
    for (size_t i = 0; i < e->count; i++)
        if (e->params[i].name == name)
            return &e->params[i];
    return NULL;
}

OSStatus
SetEventParameter(EventRef inEvent, EventParamName inName, EventParamType inType, ByteCount inSize, const void *inDataPtr)
{
    if (!inEvent || (inSize && !inDataPtr))
        return paramErr;
    void *copy = malloc(inSize ? inSize : 1);
    if (!copy)
        return memFullErr;
    if (inSize)
        memcpy(copy, inDataPtr, inSize);
    pthread_mutex_lock(&inEvent->lock);
    Param *p = find(inEvent, inName);
    if (p) {
        free(p->data);
    } else {
        if (inEvent->count == inEvent->capacity) {
            size_t cap = inEvent->capacity ? inEvent->capacity * 2 : 8;
            Param *grown = realloc(inEvent->params, cap * sizeof *grown);
            if (!grown) {
                pthread_mutex_unlock(&inEvent->lock);
                free(copy);
                return memFullErr;
            }
            inEvent->params = grown;
            inEvent->capacity = cap;
        }
        p = &inEvent->params[inEvent->count++];
        p->name = inName;
    }
    p->type = inType;
    p->size = inSize;
    p->data = copy;
    pthread_mutex_unlock(&inEvent->lock);
    return noErr;
}

OSStatus
GetEventParameter(EventRef inEvent, EventParamName inName, EventParamType inDesiredType, EventParamType *outActualType,
                  ByteCount inBufferSize, ByteCount *outActualSize, void *outData)
{
    if (!inEvent)
        return paramErr;
    pthread_mutex_lock(&inEvent->lock);
    Param *p = find(inEvent, inName);
    if (!p) {
        pthread_mutex_unlock(&inEvent->lock);
        return eventParameterNotFoundErr;
    }
    /* typeWildCard takes it as it is; other types must match (no coercion here) */
    if (inDesiredType != typeWildCard && inDesiredType != p->type) {
        pthread_mutex_unlock(&inEvent->lock);
        return errAECoercionFail;
    }
    if (outActualType)
        *outActualType = p->type;
    if (outActualSize)
        *outActualSize = p->size;
    if (outData)
        memcpy(outData, p->data, p->size < inBufferSize ? p->size : inBufferSize);
    pthread_mutex_unlock(&inEvent->lock);
    return noErr;
}

OSStatus
RemoveEventParameter(EventRef inEvent, EventParamName inName)
{
    if (!inEvent)
        return paramErr;
    pthread_mutex_lock(&inEvent->lock);
    Param *p = find(inEvent, inName);
    if (!p) {
        pthread_mutex_unlock(&inEvent->lock);
        return eventParameterNotFoundErr;
    }
    free(p->data);
    *p = inEvent->params[--inEvent->count];
    pthread_mutex_unlock(&inEvent->lock);
    return noErr;
}

EventRef
RetainEvent(EventRef inEvent)
{
    if (inEvent) {
        pthread_mutex_lock(&inEvent->lock);
        inEvent->refs++;
        pthread_mutex_unlock(&inEvent->lock);
    }
    return inEvent;
}

ItemCount
GetEventRetainCount(EventRef inEvent)
{
    return inEvent ? inEvent->refs : 0;
}

void
ReleaseEvent(EventRef inEvent)
{
    if (!inEvent)
        return;
    pthread_mutex_lock(&inEvent->lock);
    ItemCount left = --inEvent->refs;
    pthread_mutex_unlock(&inEvent->lock);
    if (left)
        return;
    for (size_t i = 0; i < inEvent->count; i++)
        free(inEvent->params[i].data);
    free(inEvent->params);
    if (inEvent->cg)
        CFRelease(inEvent->cg);
    if (inEvent->apple_event)
        FinchAppleEventDispose(inEvent->apple_event);
    pthread_mutex_destroy(&inEvent->lock);
    free(inEvent);
}

EventRef
CopyEvent(EventRef inOther)
{
    if (!inOther)
        return NULL;
    EventRef e;
    if (MacCreateEvent(NULL, inOther->event_class, inOther->kind, inOther->when, inOther->attributes, &e) != noErr)
        return NULL;
    pthread_mutex_lock(&inOther->lock);
    for (size_t i = 0; i < inOther->count; i++) {
        Param *p = &inOther->params[i];
        SetEventParameter(e, p->name, p->type, p->size, p->data);
    }
    pthread_mutex_unlock(&inOther->lock);
    FinchEventSetCGEvent(e, inOther->cg);
    return e;
}

EventRef
CopyEventAs(CFAllocatorRef inAllocator, EventRef inOther, OSType inEventClass, UInt32 inEventKind)
{
    EventRef e = CopyEvent(inOther);
    if (e)
        e->event_class = inEventClass, e->kind = inEventKind;
    return e;
}

OSType GetEventClass(EventRef inEvent) { return inEvent ? inEvent->event_class : 0; }
UInt32 GetEventKind(EventRef inEvent) { return inEvent ? inEvent->kind : 0; }
EventTime GetEventTime(EventRef inEvent) { return inEvent ? inEvent->when : 0; }

OSStatus
SetEventTime(EventRef inEvent, EventTime inTime)
{
    if (!inEvent)
        return paramErr;
    inEvent->when = inTime;
    return noErr;
}

extern OSStatus TSMProcessRawKeyCode(EventRef inEvent);
extern UInt32 TSMGetDeadKeyState(void);
extern UInt32 TSMSetDeadKeyState(UInt32 inState);

/* Script Editor asks these while a script runs. Command-period isn't watched for yet. */
Boolean
CheckEventQueueForUserCancel(void)
{
    return false;
}

/* Is this a command-key event for the character (Command-period and the like)? */
Boolean
IsCmdChar(const EventRecord *event, short test)
{
    if (!event || !(event->modifiers & cmdKey))
        return false;
    return (short)(event->message & charCodeMask) == test;
}

/* Whether the key cancels: Escape (not Clear, which types it too), or a period with Command. */
Boolean
IsUserCancelEventRef(EventRef event)
{
    if (!event || GetEventClass(event) != kEventClassKeyboard || (GetEventKind(event) != kEventRawKeyDown && GetEventKind(event) != kEventRawKeyRepeat))
        return false;
    UInt32 code = 0, modifiers = 0, plain;
    if (GetEventParameter(event, kEventParamKeyCode, typeUInt32, NULL, sizeof code, NULL, &code))
        return false;
    GetEventParameter(event, kEventParamKeyModifiers, typeUInt32, NULL, sizeof modifiers, NULL, &modifiers);
    EventRef e = CopyEvent(event);
    if (!e)
        return false;
    /* (what the key types without Command and the button) */
    plain = modifiers & 0xfe00;
    SetEventParameter(e, kEventParamKeyModifiers, typeUInt32, sizeof plain, &plain);
    UInt32 dead = TSMGetDeadKeyState();
    Boolean cancels = false;
    UniChar text[32];
    ByteCount size = 0;
    if (TSMProcessRawKeyCode(e) == noErr && GetEventParameter(e, kEventParamKeyUnicodes, typeUnicodeText, NULL, sizeof text, &size, text) == noErr)
        for (ByteCount i = 0; i < size / 2 && i < 32; i++)
            cancels |= (text[i] == kEscapeCharCode && code != kVK_ANSI_KeypadClear) || (text[i] == '.' && modifiers & cmdKey);
    TSMSetDeadKeyState(dead);
    ReleaseEvent(e);
    return cancels;
}

/* --- printed for debugging, as macOS prints them --- */

static const char *const key_names[] = {NULL, "kEventRawKeyDown", "kEventRawKeyRepeat", "kEventRawKeyUp", "kEventRawKeyModifiersChanged"};
static const char *const mouse_names[] = {NULL, "kEventMouseDown", "kEventMouseUp", NULL, NULL, "kEventMouseMoved", "kEventMouseDragged", NULL, "kEventMouseEntered",
                                          "kEventMouseExited", "kEventMouseWheelMoved", "kEventMouseScroll"};

#define FOUR(t) (int)((t) >> 24 & 0xff), (int)((t) >> 16 & 0xff), (int)((t) >> 8 & 0xff), (int)((t) & 0xff)

/* The names are the keyboard's and the mouse's events' (the others are by class and number, as an app's own are). */
void
FinchEventDescribe(EventRef e, char *name, size_t name_size, char *text, size_t text_size)
{
    const char *known = NULL;
    *text = 0;
    if (e->event_class == kEventClassKeyboard && e->kind < sizeof key_names / sizeof key_names[0])
        known = key_names[e->kind];
    if (e->event_class == kEventClassMouse && e->kind < sizeof mouse_names / sizeof mouse_names[0])
        known = mouse_names[e->kind];
    if (known)
        snprintf(name, name_size, "%s", known);
    else if (e->kind >= 0x10000)
        snprintf(name, name_size, "%c%c%c%c %c%c%c%c", FOUR(e->event_class), FOUR(e->kind));
    else
        snprintf(name, name_size, "%c%c%c%c %u", FOUR(e->event_class), (unsigned)e->kind);
    if (e->event_class == kEventClassKeyboard && e->kind >= kEventRawKeyDown && e->kind <= kEventRawKeyUp) {
        UInt32 code = 0, modifiers = 0;
        char c = ' ';
        GetEventParameter(e, kEventParamKeyCode, typeUInt32, NULL, sizeof code, NULL, &code);
        GetEventParameter(e, kEventParamKeyModifiers, typeUInt32, NULL, sizeof modifiers, NULL, &modifiers);
        GetEventParameter(e, kEventParamKeyMacCharCodes, typeChar, NULL, sizeof c, NULL, &c);
        snprintf(text, text_size, "keycode %u, keychar '%c', modifiers 0x%x", (unsigned)code, c, (unsigned)modifiers);
    }
}

void
DebugPrintEvent(EventRef inEvent)
{
    static const char *const priorities[] = {"Low", "Standard", "High"};
    EventRef e = inEvent;
    if (!e)
        return;
    char name[64], text[128], attributes[64] = "";
    FinchEventDescribe(e, name, sizeof name, text, sizeof text);
    if (e->attributes & kEventAttributeUserEvent)
        strlcat(attributes, ", UserEvent", sizeof attributes);
    if (e->attributes & kEventAttributeMonitored)
        strlcat(attributes, ", Monitored", sizeof attributes);
    if (e->sent)
        strlcat(attributes, ", HasBeenSent", sizeof attributes);
    EventPriority priority = FinchEventGetPriority(e);
    fprintf(stderr, "Displaying event %p...\n", (void *)e);
    fprintf(stderr, "   Class:           %c%c%c%c\n", FOUR(e->event_class));
    if (e->kind >= 0x10000)
        fprintf(stderr, "   Kind:            %c%c%c%c\n", FOUR(e->kind));
    else
        fprintf(stderr, "   Kind:            %u\n", (unsigned)e->kind);
    fprintf(stderr, "   When:            %-10g\n", e->when);
    fprintf(stderr, "   Priority:        %s\n", priority >= 0 && priority <= kEventPriorityHigh ? priorities[priority] : "Standard");
    fprintf(stderr, "   Attributes:      %s\n", *attributes ? attributes + 2 : "<none>");
    fprintf(stderr, "   RetainCount:     %u\n", (unsigned)e->refs);
    fprintf(stderr, "   Queued:          %s\n", e->queue ? "Yes" : "No");
    fprintf(stderr, "   Info:            %s%s%s\n", name, *text ? ", " : "", text);
    fprintf(stderr, "   Parameters:\n");
    pthread_mutex_lock(&e->lock);
    for (size_t i = 0; i < e->count; i++) {
        Param *p = &e->params[i];
        const UInt8 *bytes = p->data;
        fprintf(stderr, "        param: %c%c%c%c\n           type: %c%c%c%c\n           size: %u\n", FOUR(p->name), FOUR(p->type), (unsigned)p->size);
        if (p->size == sizeof(void *))
            fprintf(stderr, "           ptrd: %p\n", *(void **)p->data);
        fprintf(stderr, "           data: ");
        for (ByteCount j = 0; j < p->size; j++)
            fprintf(stderr, "%02X", bytes[j]);
        fprintf(stderr, "\n                 ");
        for (ByteCount j = 0; j < p->size; j++)
            fprintf(stderr, " %c", bytes[j] >= 0x20 && bytes[j] < 0x7f ? bytes[j] : ' ');
        fprintf(stderr, "\n");
    }
    pthread_mutex_unlock(&e->lock);
}
