/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * HIObject (HIObject.h): objects that are CF types and answer Carbon events. A class is a
 * handler, the events it takes and a base class; an object has its classes' handlers on its event
 * target, the most derived first, each with the data its class made for it. Delegates are other
 * objects whose handlers get an object's events before or after its own (EventTargets.c calls
 * them all).
 *
 * As on macOS: an object's destruction is sent to the delegates before it too, and archiving is
 * ignored by all (HIArchive isn't declared for 64 bits).
 */
#include "CarbonEvents_Finch.h"
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>

/* CoreFoundation's own (CFRuntime.h) */
typedef struct {
    uintptr_t _cfisa;
    uint64_t _cfinfoa;
} CFRuntimeBase;
typedef struct {
    CFIndex version;
    const char *className;
    void (*init)(CFTypeRef);
    CFTypeRef (*copy)(CFAllocatorRef, CFTypeRef);
    void (*finalize)(CFTypeRef);
    Boolean (*equal)(CFTypeRef, CFTypeRef);
    CFHashCode (*hash)(CFTypeRef);
    CFStringRef (*copyFormattingDesc)(CFTypeRef, CFDictionaryRef);
    CFStringRef (*copyDebugDesc)(CFTypeRef);
    void (*reclaim)(CFTypeRef);
    uint32_t (*refcount)(intptr_t, CFTypeRef);
    uintptr_t requiredAlignment;
} CFRuntimeClass;
extern CFTypeID _CFRuntimeRegisterClass(const CFRuntimeClass *cls);
extern CFTypeRef _CFRuntimeCreateInstance(CFAllocatorRef allocator, CFTypeID typeID, CFIndex extraBytes, unsigned char *category);

struct OpaqueHIObjectClassRef {
    CFStringRef identifier;
    HIObjectClassRef base;
    OptionBits options;
    EventHandlerUPP handler; /* NULL for a class that only others are made from */
    void *user;
    EventTypeSpec *types;
    ItemCount count;
    HIObjectRef singleton;
    CFIndex subclasses, instances;
};

struct Instance {
    struct Instance *next;
    HIObjectClassRef class;
    void *data;
};

struct OpaqueHIObjectRef {
    CFRuntimeBase runtime;
    HIObjectClassRef class; /* NULL for the event dispatcher's */
    EventTargetRef target;
    struct Instance *instances;
    CFMutableArrayRef delegates[2]; /* before and after */
};

static CFTypeID object_type;
static CFMutableDictionaryRef registered; /* class ID -> HIObjectClassRef */

static EventRef
make_event(UInt32 kind, HIObjectRef object)
{
    EventRef e = NULL;
    CreateEvent(NULL, kEventClassHIObject, kind, 0, kEventAttributeNone, &e);
    if (e && object)
        SetEventParameter(e, kEventParamHIObjectInstance, typeHIObjectRef, sizeof object, &object);
    return e;
}

static void
finalize(CFTypeRef cf)
{
    HIObjectRef o = (HIObjectRef)cf;
    EventRef e = make_event(kEventHIObjectDestruct, o);
    if (e) {
        FinchEventTargetSend(o->target, e, kEventTargetDontPropagate | kEventTargetSendToAllHandlers, true);
        ReleaseEvent(e);
    }
    FinchEventTargetDispose(o->target);
    for (struct Instance *i = o->instances, *next; i; i = next) {
        next = i->next;
        free(i);
    }
    if (o->class)
        o->class->instances--;
    for (int i = 0; i < 2; i++)
        if (o->delegates[i])
            CFRelease(o->delegates[i]);
}

static Boolean
equal(CFTypeRef a, CFTypeRef b)
{
    EventRef e = make_event(kEventHIObjectIsEqual, (HIObjectRef)a);
    Boolean same = false;
    if (!e)
        return false;
    SetEventParameter(e, kEventParamDirectObject, typeHIObjectRef, sizeof b, &b);
    if (SendEventToEventTargetWithOptions(e, HIObjectGetEventTarget((HIObjectRef)a), kEventTargetDontPropagate) == noErr)
        GetEventParameter(e, kEventParamResult, typeBoolean, NULL, sizeof same, NULL, &same);
    ReleaseEvent(e);
    return same;
}

static CFHashCode
hash(CFTypeRef cf)
{
    return (CFHashCode)cf >> 4;
}
static CFStringRef
describe(CFTypeRef cf)
{
    return CFStringCreateWithFormat(NULL, NULL, CFSTR("HIObjectRef %p"), cf);
}

static void
start(void)
{
    static const CFRuntimeClass type = {
        .className = "HIObject", .finalize = finalize, .equal = equal, .hash = hash, .copyDebugDesc = describe};
    object_type = _CFRuntimeRegisterClass(&type);
    registered = CFDictionaryCreateMutable(NULL, 0, &kCFCopyStringDictionaryKeyCallBacks, NULL);
}

static void
prepare(void)
{
    static pthread_once_t once = PTHREAD_ONCE_INIT;
    pthread_once(&once, start);
}

static HIObjectClassRef
lookup(CFStringRef identifier)
{
    prepare();
    return identifier ? (HIObjectClassRef)CFDictionaryGetValue(registered, identifier) : NULL;
}

/* An object of no class, for an event target that is there from the start. */
HIObjectRef
FinchHIObjectCreateForTarget(EventTargetRef target, CFStringRef identifier)
{
    prepare();
    HIObjectRef o = (HIObjectRef)_CFRuntimeCreateInstance(NULL, object_type, sizeof *o - sizeof(CFRuntimeBase), NULL);
    o->target = target;
    if (identifier) {
        HIObjectClassRef c = calloc(1, sizeof *c);
        c->identifier = identifier;
        c->instances = 1;
        o->class = c;
    }
    return o;
}

/* --- classes --- */

OSStatus
HIObjectRegisterSubclass(CFStringRef inClassID, CFStringRef inBaseClassID, OptionBits inOptions, EventHandlerUPP inConstructProc,
                         ItemCount inNumEvents, const EventTypeSpec *inEventList, void *inConstructData, HIObjectClassRef *outClassRef)
{
    if (!inClassID || inOptions & ~(OptionBits)kHIClassOptionSingleton)
        return paramErr;
    if (inConstructProc) {
        bool constructs = false, destructs = false;
        for (ItemCount i = 0; inEventList && i < inNumEvents; i++)
            if (inEventList[i].eventClass == kEventClassHIObject) {
                constructs |= inEventList[i].eventKind == kEventHIObjectConstruct;
                destructs |= inEventList[i].eventKind == kEventHIObjectDestruct;
            }
        if (!constructs || !destructs)
            return paramErr;
    }
    HIObjectClassRef base = lookup(inBaseClassID);
    if (inBaseClassID && !base)
        return paramErr;
    if (base && base->options & kHIClassOptionSingleton)
        return hiObjectCannotSubclassSingletonErr;
    if (lookup(inClassID))
        return hiObjectClassExistsErr;

    HIObjectClassRef c = calloc(1, sizeof *c);
    if (!c)
        return memFullErr;
    c->identifier = CFStringCreateCopy(NULL, inClassID);
    c->base = base;
    c->options = inOptions;
    c->handler = inConstructProc;
    c->user = inConstructData;
    if (inConstructProc) {
        c->count = inNumEvents;
        c->types = malloc(inNumEvents * sizeof *c->types);
        memcpy(c->types, inEventList, inNumEvents * sizeof *c->types);
    }
    if (base)
        base->subclasses++;
    CFDictionarySetValue(registered, c->identifier, c);
    if (outClassRef)
        *outClassRef = c;
    return noErr;
}

OSStatus
HIObjectUnregisterClass(HIObjectClassRef inClassRef)
{
    if (!inClassRef)
        return paramErr;
    if (inClassRef->singleton && CFGetRetainCount(inClassRef->singleton) == 1) {
        CFRelease(inClassRef->singleton);
        inClassRef->singleton = NULL;
    }
    if (inClassRef->instances)
        return hiObjectClassHasInstancesErr;
    if (inClassRef->subclasses)
        return hiObjectClassHasSubclassesErr;
    if (inClassRef->base)
        inClassRef->base->subclasses--;
    CFDictionaryRemoveValue(registered, inClassRef->identifier);
    CFRelease(inClassRef->identifier);
    free(inClassRef->types);
    free(inClassRef);
    return noErr;
}

/* --- objects --- */

/* The object as one of the class, once it is one of the base class. */
static OSStatus
construct(HIObjectRef o, HIObjectClassRef c)
{
    OSStatus status = c->base ? construct(o, c->base) : noErr;
    if (status)
        return status;
    if (o->class)
        o->class->instances--;
    o->class = c;
    c->instances++;
    if (!c->handler)
        return noErr;

    /* (called by itself, not through the target, with the class's own data) */
    EventRef e = make_event(kEventHIObjectConstruct, o);
    if (!e)
        return memFullErr;
    status = c->handler(NULL, e, c->user);
    void *data = NULL;
    bool made = !status && GetEventParameter(e, kEventParamHIObjectInstance, typeVoidPtr, NULL, sizeof data, NULL, &data) == noErr;
    ReleaseEvent(e);
    if (status)
        return status;
    if (made) {
        struct Instance *i = malloc(sizeof *i);
        *i = (struct Instance){o->instances, c, data};
        o->instances = i;
    }
    return InstallEventHandler(o->target, c->handler, c->count, c->types, made ? data : c->user, NULL);
}

OSStatus
HIObjectCreate(CFStringRef inClassID, EventRef inConstructData, HIObjectRef *outObject)
{
    if (!inClassID || !outObject ||
        (inConstructData &&
         (GetEventClass(inConstructData) != kEventClassHIObject || GetEventKind(inConstructData) != kEventHIObjectInitialize)))
        return paramErr;
    HIObjectClassRef c = lookup(inClassID);
    if (!c)
        return paramErr;
    if (!c->handler)
        return hiObjectClassIsAbstractErr;
    if (c->singleton) {
        *outObject = (HIObjectRef)CFRetain(c->singleton);
        return noErr;
    }
    HIObjectRef o = (HIObjectRef)_CFRuntimeCreateInstance(NULL, object_type, sizeof *o - sizeof(CFRuntimeBase), NULL);
    if (!o)
        return memFullErr;
    o->target = FinchEventTargetCreate(o);
    OSStatus status = construct(o, c);
    if (!status) {
        EventRef e = inConstructData ? RetainEvent(inConstructData) : make_event(kEventHIObjectInitialize, NULL);
        status = SendEventToEventTargetWithOptions(e, o->target, kEventTargetDontPropagate);
        ReleaseEvent(e);
    }
    if (status) {
        CFRelease(o);
        return status;
    }
    if (c->options & kHIClassOptionSingleton)
        c->singleton = (HIObjectRef)CFRetain(o);
    *outObject = o;
    return noErr;
}

OSStatus
HIObjectCreateFromBundle(CFBundleRef inBundle, HIObjectRef *outObject)
{
    if (!inBundle || !outObject || CFGetTypeID(inBundle) != CFBundleGetTypeID())
        return paramErr;
    *outObject = NULL;
    OSStatus (*create)(HIObjectRef *) = (OSStatus (*)(HIObjectRef *))CFBundleGetFunctionPointerForName(inBundle, CFSTR("CreateHIObject"));
    return create ? create(outObject) : cfragNoSymbolErr;
}

EventTargetRef
HIObjectGetEventTarget(HIObjectRef inObject)
{
    return inObject ? inObject->target : NULL;
}
HIObjectRef
HIObjectFromEventTarget(EventTargetRef inTarget)
{
    return inTarget ? FinchEventTargetGetObject(inTarget) : NULL;
}
CFStringRef
HIObjectCopyClassID(HIObjectRef inObject)
{
    return inObject && inObject->class ? CFStringCreateCopy(NULL, inObject->class->identifier) : NULL;
}
Boolean
HIObjectIsArchivingIgnored(HIObjectRef inObject)
{
    return true;
}

static HIObjectClassRef
class_of(HIObjectRef o, CFStringRef identifier)
{
    HIObjectClassRef wanted = lookup(identifier), c = wanted && o ? o->class : NULL;
    while (c && c != wanted)
        c = c->base;
    return c;
}

Boolean
HIObjectIsOfClass(HIObjectRef inObject, CFStringRef inObjectClassID)
{
    return class_of(inObject, inObjectClassID) != NULL;
}

void *
HIObjectDynamicCast(HIObjectRef inObject, CFStringRef inClassID)
{
    HIObjectClassRef c = class_of(inObject, inClassID);
    for (struct Instance *i = c ? inObject->instances : NULL; i; i = i->next)
        if (i->class == c)
            return i->data;
    return NULL;
}

/* --- delegates --- */

CFArrayRef
FinchHIObjectGetDelegates(HIObjectRef o, bool after)
{
    return o->delegates[after];
}

static void
tell(HIObjectRef o, HIObjectRef delegate, UInt32 kind)
{
    EventRef e = NULL;
    if (CreateEvent(NULL, kEventClassDelegate, kind, 0, kEventAttributeNone, &e))
        return;
    SetEventParameter(e, kEventParamDirectObject, typeHIObjectRef, sizeof delegate, &delegate);
    SetEventParameter(e, kEventParamDelegateTarget, typeHIObjectRef, sizeof o, &o);
    SendEventToEventTargetWithOptions(e, delegate->target, kEventTargetDontPropagate | kEventTargetSendToAllHandlers);
    ReleaseEvent(e);
}

OSStatus
HIObjectAddDelegate(HIObjectRef inObject, HIObjectRef inDelegate, HIDelegatePosition inPosition)
{
    if (!inObject || !inDelegate || (inPosition != kHIDelegateBefore && inPosition != kHIDelegateAfter))
        return paramErr;
    CFMutableArrayRef *list = &inObject->delegates[inPosition == kHIDelegateAfter];
    if (!*list)
        *list = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
    for (CFIndex i = 0; i < CFArrayGetCount(*list); i++)
        if (CFArrayGetValueAtIndex(*list, i) == inDelegate)
            return hiObjectDelegateAlreadyExistsErr;
    CFArrayInsertValueAtIndex(*list, inPosition == kHIDelegateBefore ? 0 : CFArrayGetCount(*list), inDelegate);
    tell(inObject, inDelegate, kEventDelegateInstalled);
    return noErr;
}

OSStatus
HIObjectRemoveDelegate(HIObjectRef inObject, HIObjectRef inDelegate, HIDelegatePosition inPosition)
{
    if (!inObject || !inDelegate || inPosition > kHIDelegateAfter)
        return paramErr;
    bool found = false;
    CFRetain(inDelegate);
    for (int after = 0; after < 2; after++) {
        CFMutableArrayRef list = inObject->delegates[after];
        if (inPosition == (after ? kHIDelegateBefore : kHIDelegateAfter) || !list)
            continue;
        for (CFIndex i = 0; i < CFArrayGetCount(list); i++)
            if (CFArrayGetValueAtIndex(list, i) == inDelegate) {
                CFArrayRemoveValueAtIndex(list, i);
                tell(inObject, inDelegate, kEventDelegateRemoved);
                found = true;
                break;
            }
    }
    CFRelease(inDelegate);
    return found ? noErr : hiObjectDelegateNotFoundErr;
}

OSStatus
HIObjectCopyDelegates(HIObjectRef inObject, CFDictionaryRef *outDelegates)
{
    if (!inObject || !outDelegates)
        return paramErr;
    CFMutableDictionaryRef d = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    if (!d)
        return memFullErr;
    if (inObject->delegates[0])
        CFDictionarySetValue(d, kHIDelegateBeforeKey, inObject->delegates[0]);
    if (inObject->delegates[1])
        CFDictionarySetValue(d, kHIDelegateAfterKey, inObject->delegates[1]);
    *outDelegates = d;
    return noErr;
}

/* --- what every object does with its events, after its classes' handlers --- */

static void
initialize(HIObjectRef o, EventRef e)
{
    static const EventParamName names[2] = {kEventParamBeforeDelegates, kEventParamAfterDelegates};
    for (int after = 0; after < 2; after++) {
        CFArrayRef list = NULL;
        if (GetEventParameter(e, names[after], typeCFArrayRef, NULL, sizeof list, NULL, &list) || !list ||
            CFGetTypeID(list) != CFArrayGetTypeID())
            continue;
        if (o->delegates[after])
            CFRelease(o->delegates[after]);
        o->delegates[after] = CFArrayCreateMutableCopy(NULL, 0, list);
        for (CFIndex i = 0; i < CFArrayGetCount(list); i++)
            tell(o, (HIObjectRef)CFArrayGetValueAtIndex(list, i), kEventDelegateInstalled);
    }
}

static void
print_delegates(CFArrayRef list, const char *where)
{
    CFIndex count = list ? CFArrayGetCount(list) : 0;
    if (count)
        fprintf(stderr, "    Delegates %-10s:\n", where);
    for (CFIndex i = 0; i < count; i++) {
        HIObjectRef d = (HIObjectRef)CFArrayGetValueAtIndex(list, i);
        char name[256] = "";
        if (d->class)
            CFStringGetCString(d->class->identifier, name, sizeof name, kCFStringEncodingUTF8);
        fprintf(stderr, "        %p \"%s\"\n", (void *)d, name);
    }
}

OSStatus
FinchHIObjectHandleEvent(HIObjectRef o, EventRef e)
{
    if (GetEventClass(e) != kEventClassHIObject)
        return eventNotHandledErr;
    switch (GetEventKind(e)) {
    case kEventHIObjectInitialize:
        initialize(o, e);
        return noErr;
    case kEventHIObjectIsEqual: {
        HIObjectRef other = NULL;
        GetEventParameter(e, kEventParamDirectObject, typeHIObjectRef, NULL, sizeof other, NULL, &other);
        Boolean same = other == o;
        SetEventParameter(e, kEventParamResult, typeBoolean, sizeof same, &same);
        return noErr;
    }
    case kEventHIObjectPrintDebugInfo:
        fprintf(stderr, "HIObject\n    %-20s: %ld\n    %-20s: %p\n    %-20s: %p\n", "Ref count",
                CFGetRetainCount(o) - 1 /* (this event's) */, "Event Target", (void *)o->target, "Event Handler",
                FinchEventTargetGetFirstHandler(o->target));
        print_delegates(o->delegates[0], "before");
        print_delegates(o->delegates[1], "after");
        return noErr;
    default:
        return eventNotHandledErr;
    }
}

void
HIObjectPrintDebugInfo(HIObjectRef inObject)
{
    EventRef e = make_event(kEventHIObjectPrintDebugInfo, inObject);
    SendEventToEventTargetWithOptions(e, HIObjectGetEventTarget(inObject), kEventTargetDontPropagate | kEventTargetSendToAllHandlers);
    ReleaseEvent(e);
}
