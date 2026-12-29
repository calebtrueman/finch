/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The Component Manager (Components.h): components that this process registers, as a
 * routine or from the 'thng' resources of a bundle, their instances, and calls to them.
 *
 * They're kept by type, subtype and maker, a new one before those it equals, and that's
 * the order they're found in. A call's parameters begin with the instance. AppleScript and
 * the generic scripting system are here from the start; OpenScripting has their calls.
 */
#include "CarbonCore_Finch.h"

#include <pthread.h>

struct component {
    ComponentDescription is;
    ComponentRoutineUPP routine;
    Handle name, info, icon;
    long refcon;
    FSRef file; /* what it was registered from */
    bool has_file, wants_register, wants_unregister;
    SInt32 version;
    ResourceSpec name_at, info_at, icon_at, code_at;
    struct component *captured_by;
    struct component *next;
};

struct instance {
    struct component *of;
    Handle storage;
    OSErr error;
    struct instance *next;
};

FINCH_HIDDEN OSErr _FinchResourceFileRef(ResFileRefNum number, FSRef *ref);
static ComponentResult scripting(ComponentParameters *cp, Handle storage);

#define SCRIPTING (cmpThreadSafe | 0x1fe) /* compiling, source, coercion, sending, recording, convenience, dialects, events */
static struct component generic = {.is = {'osa ', 'scpt', 'appl', SCRIPTING, 0}, .routine = scripting};
static struct component applescript = {.is = {'osa ', 'ascr', 'appl', SCRIPTING, 0}, .routine = scripting, .next = &generic};
static struct component *components = &applescript;
static struct instance *instances;
static SInt32 seed = 1;
static struct { OSType type; SInt32 seed; } type_seeds[256];
static pthread_mutex_t lock = PTHREAD_RECURSIVE_MUTEX_INITIALIZER;
static _Thread_local CSComponentsThreadMode thread_mode;

static ComponentResult
scripting(ComponentParameters *cp, Handle storage)
{
    (void)storage;
    return cp->what == kComponentCanDoSelect ? 1 : cp->what < 0 ? noErr : badComponentSelector;
}

static struct instance *
instance_of(ComponentInstance ci)
{
    struct instance *each = instances;
    while (each && each != (struct instance *)ci)
        each = each->next;
    return each;
}

/* A component, or that of an instance, which every call takes too. */
static struct component *
component_of(Component component)
{
    for (struct component *each = components; each; each = each->next)
        if (each == (struct component *)component)
            return each;
    struct instance *instance = instance_of((ComponentInstance)component);
    return instance ? instance->of : NULL;
}

static void
changed(OSType type)
{
    seed++;
    for (size_t i = 0; i < sizeof type_seeds / sizeof *type_seeds; i++) {
        if (type_seeds[i].type == type || !type_seeds[i].seed) {
            type_seeds[i].type = type;
            type_seeds[i].seed = seed;
            return;
        }
    }
}

static int
compare(const ComponentDescription *a, const ComponentDescription *b)
{
#define BY(field) if (a->field != b->field) return a->field < b->field ? -1 : 1
    BY(componentType);
    BY(componentSubType);
    BY(componentManufacturer);
    return 0;
}

static bool
matches(const struct component *component, const ComponentDescription *looking)
{
    const ComponentDescription *is = &component->is;
    return !component->captured_by &&
           (!looking || ((!looking->componentType || looking->componentType == is->componentType) &&
                         (!looking->componentSubType || looking->componentSubType == is->componentSubType) &&
                         (!looking->componentManufacturer || looking->componentManufacturer == is->componentManufacturer) &&
                         !((looking->componentFlags ^ is->componentFlags) & looking->componentFlagsMask)));
}

static void
take_out(struct component *component)
{
    struct component **link = &components;
    while (*link != component)
        link = &(*link)->next;
    *link = component->next;
}

/* Called with the lock. */
static void
place(struct component *component, bool last)
{
    struct component **link = &components;
    while (*link && (last ? (*link)->is.componentType <= component->is.componentType : compare(&(*link)->is, &component->is) < 0))
        link = &(*link)->next;
    component->next = *link;
    *link = component;
}

static struct component *
put_in(struct component *component, bool last)
{
    pthread_mutex_lock(&lock);
    place(component, last);
    changed(component->is.componentType);
    pthread_mutex_unlock(&lock);
    return component;
}

static Handle
copy_of(Handle handle)
{
    return handle && !HandToHand(&handle) ? handle : NULL;
}

static void
discard(struct component *component)
{
    Handle handles[] = {component->name, component->info, component->icon};
    for (int i = 0; i < 3; i++)
        if (handles[i])
            DisposeHandle(handles[i]);
    free(component);
}

#pragma mark - Calls

ComponentResult
CallComponentDispatch(ComponentParameters *cp)
{
    ComponentInstance ci = (ComponentInstance)cp->params[0], own = NULL;
    pthread_mutex_lock(&lock);
    struct instance *instance = instance_of(ci);
    pthread_mutex_unlock(&lock);
    if (!instance) { /* a component is called through an instance for the occasion */
        if (OpenAComponent((Component)ci, &own))
            return badComponentInstance;
        instance = (struct instance *)own;
    }
    ComponentResult result = instance->of->routine(cp, instance->storage);
    if (own)
        CloseComponent(own);
    return result;
}

static ComponentResult
call(ComponentInstance ci, SInt16 what, int count, long a, long b, long c)
{
    struct {
        UInt8 flags, size;
        SInt16 what;
        UInt32 padding;
        long params[4];
    } parameters = {0, (UInt8)(8 * (count + 1)), what, 0, {(long)ci, a, b, c}};
    return CallComponentDispatch((ComponentParameters *)&parameters);
}

ComponentResult CallComponentOpen(ComponentInstance ci, ComponentInstance self) { return call(ci, kComponentOpenSelect, 1, (long)self, 0, 0); }
ComponentResult CallComponentClose(ComponentInstance ci, ComponentInstance self) { return call(ci, kComponentCloseSelect, 1, (long)self, 0, 0); }
ComponentResult CallComponentCanDo(ComponentInstance ci, SInt16 ftnNumber) { return call(ci, kComponentCanDoSelect, 1, ftnNumber, 0, 0); }
ComponentResult CallComponentVersion(ComponentInstance ci) { return call(ci, kComponentVersionSelect, 0, 0, 0, 0); }
ComponentResult CallComponentRegister(ComponentInstance ci) { return call(ci, kComponentRegisterSelect, 0, 0, 0, 0); }
ComponentResult CallComponentTarget(ComponentInstance ci, ComponentInstance target) { return call(ci, kComponentTargetSelect, 1, (long)target, 0, 0); }
ComponentResult CallComponentUnregister(ComponentInstance ci) { return call(ci, kComponentUnregisterSelect, 0, 0, 0, 0); }

ComponentResult
CallComponentGetMPWorkFunction(ComponentInstance ci, ComponentMPWorkFunctionUPP *workFunction, void **refCon)
{
    return call(ci, kComponentGetMPWorkFunctionSelect, 2, (long)workFunction, (long)refCon, 0);
}

ComponentResult
CallComponentGetPublicResource(ComponentInstance ci, OSType resourceType, SInt16 resourceID, Handle *resource)
{
    return call(ci, kComponentGetPublicResourceSelect, 3, resourceType, resourceID, (long)resource);
}

/* The other's instance is the first parameter there. */
ComponentResult
DelegateComponentCall(ComponentParameters *originalParams, ComponentInstance ci)
{
    long copy[2 + 256 / sizeof(long)];
    memcpy(copy, originalParams, offsetof(ComponentParameters, params) + originalParams->paramSize);
    ((ComponentParameters *)copy)->params[0] = (long)ci;
    return CallComponentDispatch((ComponentParameters *)copy);
}

/* The function takes the storage, if it's to have it, and the parameters after the instance. (What it doesn't take
   it doesn't look at, so all are passed.) */
static ComponentResult
call_function(bool with_storage, Handle storage, ComponentParameters *params, ProcPtr function)
{
    typedef ComponentResult (*Function)(long, long, long, long, long, long, long, long, long, long, long, long, long, long, long, long);
    long p[16] = {(long)storage}, *first = with_storage ? p + 1 : p;
    size_t count = params->paramSize / sizeof(long);
    for (size_t i = 1; i < count && i < 16; i++)
        first[i - 1] = params->params[i];
    return ((Function)(void *)function)(p[0], p[1], p[2], p[3], p[4], p[5], p[6], p[7], p[8], p[9], p[10], p[11], p[12], p[13], p[14], p[15]);
}

ComponentResult CallComponentFunction(ComponentParameters *params, ComponentFunctionUPP func) { return call_function(false, NULL, params, (ProcPtr)func); }

ComponentResult
CallComponentFunctionWithStorage(Handle storage, ComponentParameters *params, ComponentFunctionUPP func)
{
    return call_function(true, storage, params, (ProcPtr)func);
}

ComponentResult
CallComponentFunctionWithStorageProcInfo(Handle storage, ComponentParameters *params, ProcPtr func, ProcInfoType funcProcInfo)
{
    (void)funcProcInfo;
    return call_function(true, storage, params, func);
}

#pragma mark - Instances

/* A component of a bundle has a function there, whose name its 'dlle' resource has. */
static OSErr
load_routine(struct component *component)
{
    if (component->routine)
        return noErr;
    if (!component->has_file)
        return (OSErr)badComponentInstance;
    ResFileRefNum file = -1;
    Handle code = NULL;
    OSErr error = OpenAComponentResFile((Component)component, &file);
    if (error)
        return error;
    ResFileRefNum before = CurResFile();
    UseResFile(file);
    if (component->code_at.resType == 'dlle')
        code = Get1Resource('dlle', component->code_at.resID);
    CFStringRef name = code && *code ? CFStringCreateWithBytes(NULL, (const UInt8 *)*code, (CFIndex)strnlen(*code, (size_t)GetHandleSize(code)), kCFStringEncodingUTF8, false) : NULL;
    UseResFile(before);
    CloseComponentResFile(file);
    CFURLRef url = CFURLCreateFromFSRef(NULL, &component->file);
    CFBundleRef bundle = NULL;
    while (url && !bundle) { /* the file is somewhere in the bundle */
        CFStringRef extension = CFURLCopyPathExtension(url);
        if (extension && CFURLHasDirectoryPath(url))
            bundle = CFBundleCreate(NULL, url);
        if (extension)
            CFRelease(extension);
        CFURLRef up = CFURLCreateCopyDeletingLastPathComponent(NULL, url);
        bool top = !up || CFStringGetLength(CFURLGetString(up)) >= CFStringGetLength(CFURLGetString(url));
        CFRelease(url);
        url = up;
        if (top && url) {
            CFRelease(url);
            url = NULL;
        }
    }
    if (url)
        CFRelease(url);
    if (bundle && name)
        component->routine = (ComponentRoutineUPP)CFBundleGetFunctionPointerForName(bundle, name); /* (the bundle stays, as its code does) */
    if (name)
        CFRelease(name);
    return component->routine ? noErr : paramErr;
}

static OSErr
open_instance(struct component *component, ComponentInstance *out)
{
    *out = NULL;
    OSErr error = load_routine(component);
    if (error)
        return error;
    struct instance *instance = calloc(1, sizeof *instance);
    instance->of = component;
    pthread_mutex_lock(&lock);
    instance->next = instances;
    instances = instance;
    pthread_mutex_unlock(&lock);
    error = (OSErr)CallComponentOpen((ComponentInstance)instance, (ComponentInstance)instance);
    if (error) {
        pthread_mutex_lock(&lock);
        struct instance **link = &instances;
        while (*link != instance)
            link = &(*link)->next;
        *link = instance->next;
        pthread_mutex_unlock(&lock);
        free(instance);
        return error;
    }
    *out = (ComponentInstance)instance;
    return noErr;
}

OSErr
OpenAComponent(Component aComponent, ComponentInstance *ci)
{
    pthread_mutex_lock(&lock);
    struct component *component = component_of(aComponent);
    pthread_mutex_unlock(&lock);
    ComponentInstance made = NULL;
    OSErr error = !component ? invalidComponentID :
                  thread_mode == kCSAcceptThreadSafeComponentsOnlyMode && !(component->is.componentFlags & cmpThreadSafe) ? componentNotThreadSafeErr :
                  open_instance(component, &made);
    if (ci)
        *ci = made;
    return error;
}

ComponentInstance
OpenComponent(Component aComponent)
{
    ComponentInstance ci = NULL;
    OpenAComponent(aComponent, &ci);
    return ci;
}

OSErr
OpenADefaultComponent(OSType componentType, OSType componentSubType, ComponentInstance *ci)
{
    ComponentDescription looking = {componentType, componentSubType, 0, 0, 0};
    Component component = FindNextComponent(NULL, &looking);
    if (component)
        return OpenAComponent(component, ci);
    if (ci)
        *ci = NULL;
    return cantFindHandler;
}

ComponentInstance
OpenDefaultComponent(OSType componentType, OSType componentSubType)
{
    ComponentInstance ci = NULL;
    OpenADefaultComponent(componentType, componentSubType, &ci);
    return ci;
}

OSErr
CloseComponent(ComponentInstance aComponentInstance)
{
    pthread_mutex_lock(&lock);
    struct instance *instance = instance_of(aComponentInstance);
    pthread_mutex_unlock(&lock);
    if (!instance)
        return invalidComponentID;
    OSErr error = (OSErr)CallComponentClose(aComponentInstance, aComponentInstance);
    pthread_mutex_lock(&lock);
    struct instance **link = &instances;
    while (*link && *link != instance)
        link = &(*link)->next;
    if (*link)
        *link = instance->next;
    pthread_mutex_unlock(&lock);
    free(instance);
    return error;
}

/* (reading it clears it) */
OSErr
GetComponentInstanceError(ComponentInstance aComponentInstance)
{
    pthread_mutex_lock(&lock);
    struct instance *instance = instance_of(aComponentInstance);
    OSErr error = instance ? instance->error : invalidComponentID;
    if (instance)
        instance->error = noErr;
    pthread_mutex_unlock(&lock);
    return error;
}

void
SetComponentInstanceError(ComponentInstance aComponentInstance, OSErr theError)
{
    pthread_mutex_lock(&lock);
    struct instance *instance = instance_of(aComponentInstance);
    if (instance)
        instance->error = theError;
    pthread_mutex_unlock(&lock);
}

Handle
GetComponentInstanceStorage(ComponentInstance aComponentInstance)
{
    pthread_mutex_lock(&lock);
    struct instance *instance = instance_of(aComponentInstance);
    Handle storage = instance ? instance->storage : NULL;
    pthread_mutex_unlock(&lock);
    return storage;
}

void
SetComponentInstanceStorage(ComponentInstance aComponentInstance, Handle theStorage)
{
    pthread_mutex_lock(&lock);
    struct instance *instance = instance_of(aComponentInstance);
    if (instance)
        instance->storage = theStorage;
    pthread_mutex_unlock(&lock);
}

static long
count_instances(const struct component *component)
{
    long count = 0;
    for (struct instance *each = instances; component && each; each = each->next)
        count += each->of == component;
    return count;
}

long
CountComponentInstances(Component aComponent)
{
    pthread_mutex_lock(&lock);
    long count = count_instances(component_of(aComponent));
    pthread_mutex_unlock(&lock);
    return count;
}

#pragma mark - Registering and finding

Component
RegisterComponent(ComponentDescription *cd, ComponentRoutineUPP componentEntryPoint, SInt16 global, Handle componentName, Handle componentInfo, Handle componentIcon)
{
    if (!cd)
        return NULL;
    struct component *component = calloc(1, sizeof *component);
    component->is = *cd;
    component->is.componentFlagsMask = 0;
    component->routine = componentEntryPoint;
    component->name = copy_of(componentName);
    component->info = copy_of(componentInfo);
    component->icon = copy_of(componentIcon);
    component->wants_register = cd->componentFlags & cmpWantsRegisterMessage;
    return (Component)put_in(component, global & registerComponentAfterExisting);
}

OSErr
UnregisterComponent(Component aComponent)
{
    pthread_mutex_lock(&lock);
    struct component *component = component_of(aComponent);
    OSErr error = !component || component == &applescript || component == &generic ? invalidComponentID : count_instances(component) ? validInstancesExist : noErr;
    pthread_mutex_unlock(&lock);
    if (error)
        return error;
    ComponentInstance ci = NULL;
    if (component->wants_unregister && !open_instance(component, &ci)) {
        CallComponentUnregister(ci);
        CloseComponent(ci);
    }
    pthread_mutex_lock(&lock);
    take_out(component);
    for (struct component *each = components; each; each = each->next)
        if (each->captured_by == component)
            each->captured_by = NULL;
    changed(component->is.componentType);
    pthread_mutex_unlock(&lock);
    discard(component);
    return noErr;
}

/* Components that want to be asked whether they can be here are asked when somebody first looks for one. */
static void
ask_the_new(void)
{
    for (;;) {
        pthread_mutex_lock(&lock);
        struct component *component = components;
        while (component && !component->wants_register)
            component = component->next;
        if (component)
            component->wants_register = false;
        pthread_mutex_unlock(&lock);
        if (!component)
            return;
        ComponentInstance ci = NULL;
        bool stays = !open_instance(component, &ci) && !CallComponentRegister(ci);
        if (ci)
            CloseComponent(ci);
        if (!stays)
            UnregisterComponent((Component)component);
    }
}

Component
FindNextComponent(Component aComponent, ComponentDescription *looking)
{
    ask_the_new();
    pthread_mutex_lock(&lock);
    struct component *component = aComponent ? component_of(aComponent) : NULL;
    component = aComponent ? component ? component->next : NULL : components;
    while (component && !matches(component, looking))
        component = component->next;
    pthread_mutex_unlock(&lock);
    return (Component)component;
}

long
CountComponents(ComponentDescription *looking)
{
    ask_the_new();
    long count = 0;
    pthread_mutex_lock(&lock);
    for (struct component *component = components; component; component = component->next)
        count += matches(component, looking);
    pthread_mutex_unlock(&lock);
    return count;
}

SInt32 GetComponentListModSeed(void) { return seed; }

SInt32
GetComponentTypeModSeed(OSType componentType)
{
    SInt32 found = 0;
    pthread_mutex_lock(&lock);
    for (size_t i = 0; i < sizeof type_seeds / sizeof *type_seeds && type_seeds[i].seed; i++)
        if (type_seeds[i].type == componentType)
            found = type_seeds[i].seed;
    pthread_mutex_unlock(&lock);
    return found;
}

/* In front of the first that's the same but for what `flags` leaves open. */
OSErr
SetDefaultComponent(Component aComponent, SInt16 flags)
{
    pthread_mutex_lock(&lock);
    struct component *component = component_of(aComponent);
    if (component) {
        take_out(component);
        const ComponentDescription *a = &component->is;
        struct component **link = &components;
        for (; *link; link = &(*link)->next) {
            const ComponentDescription *b = &(*link)->is;
            if (a->componentType == b->componentType && (flags & defaultComponentAnySubType || a->componentSubType == b->componentSubType) &&
                (flags & defaultComponentAnyManufacturer || a->componentManufacturer == b->componentManufacturer) &&
                (flags & defaultComponentAnyFlags || a->componentFlags == b->componentFlags))
                break;
        }
        if (*link) {
            component->next = *link;
            *link = component;
        } else {
            place(component, true);
        }
    }
    pthread_mutex_unlock(&lock);
    return component ? noErr : invalidComponentID;
}

/* One that's captured isn't found any more, but whoever has it can use it. */
Component
CaptureComponent(Component capturedComponent, Component capturingComponent)
{
    pthread_mutex_lock(&lock);
    struct component *component = component_of(capturedComponent), *by = component_of(capturingComponent);
    bool captured = component && by && !component->captured_by;
    if (captured) {
        component->captured_by = by;
        changed(component->is.componentType);
    }
    pthread_mutex_unlock(&lock);
    return captured ? (Component)component : NULL;
}

OSErr
UncaptureComponent(Component aComponent)
{
    pthread_mutex_lock(&lock);
    struct component *component = component_of(aComponent);
    OSErr error = !component ? invalidComponentID : component->captured_by ? noErr : componentNotCaptured;
    if (!error) {
        component->captured_by = NULL;
        changed(component->is.componentType);
    }
    pthread_mutex_unlock(&lock);
    return error;
}

long
GetComponentRefcon(Component aComponent)
{
    pthread_mutex_lock(&lock);
    struct component *component = component_of(aComponent);
    long refcon = component ? component->refcon : 0;
    pthread_mutex_unlock(&lock);
    return refcon;
}

void
SetComponentRefcon(Component aComponent, long theRefcon)
{
    pthread_mutex_lock(&lock);
    struct component *component = component_of(aComponent);
    if (component)
        component->refcon = theRefcon;
    pthread_mutex_unlock(&lock);
}

/* What a component has is put in the handle; without it the handle stays as it was. */
static void
give(struct component *component, Handle own, ResourceSpec at, const char *text, Handle out)
{
    Handle found = NULL;
    if (!out)
        return;
    if (own) {
        PtrToXHand(*own, out, GetHandleSize(own));
    } else if (text) {
        char length = (char)strlen(text);
        PtrToXHand(&length, out, 1);
        PtrAndHand(text, out, length);
    } else if (at.resType && !GetComponentResource((Component)component, at.resType, at.resID, &found)) {
        PtrToXHand(*found, out, GetHandleSize(found));
        DisposeHandle(found);
    }
}

OSErr
GetComponentInfo(Component aComponent, ComponentDescription *cd, Handle componentName, Handle componentInfo, Handle componentIcon)
{
    pthread_mutex_lock(&lock);
    struct component *component = component_of(aComponent);
    pthread_mutex_unlock(&lock);
    if (!component)
        return invalidComponentID;
    if (cd)
        *cd = component->is;
    give(component, component->name, component->name_at, component == &applescript ? "AppleScript" : component == &generic ? "Generic Scripting System" : NULL, componentName);
    give(component, component->info, component->info_at,
         component == &applescript ? "AppleScript." : component == &generic ? "Transparently supports all installed OSA scripting systems." : NULL, componentInfo);
    give(component, component->icon, component->icon_at, NULL, componentIcon);
    return noErr;
}

CSComponentsThreadMode CSGetComponentsThreadMode(void) { return thread_mode; }
void CSSetComponentsThreadMode(CSComponentsThreadMode mode) { thread_mode = mode; }

/* None is an alias here ('thga' resources aren't read), and what isn't has none, as on macOS. */
Component
ResolveComponentAlias(Component aComponent)
{
    (void)aComponent;
    return NULL;
}

#pragma mark - Components in resources

static bool
is_newer(const struct component *component, SInt32 flags)
{
    ComponentDescription looking = component->is;
    looking.componentFlagsMask = flags & componentAutoVersionIncludeFlags ? 0xffffffff : 0;
    Component old = FindNextComponent(NULL, &looking);
    if (!old)
        return true;
    SInt32 version = ((struct component *)old)->has_file ? ((struct component *)old)->version : CallComponentVersion((ComponentInstance)old);
    if (version >= component->version)
        return false;
    UnregisterComponent(old);
    return true;
}

/* A 'thng' with a function for this processor. */
static struct component *
register_resource(ComponentResourceHandle cr, const FSRef *file, SInt16 global, const ComponentDescription *only, UInt32 count)
{
    const ExtComponentResource *thing = cr ? (const ExtComponentResource *)*cr : NULL;
    size_t size = thing ? (size_t)GetHandleSize((Handle)cr) : 0;
    if (size < offsetof(ExtComponentResource, platformArray) || !(thing->componentRegisterFlags & componentHasMultiplePlatforms))
        return NULL;
    const ComponentPlatformInfo *platform = NULL;
    for (SInt32 i = 0; i < thing->count && offsetof(ExtComponentResource, platformArray) + (size_t)(i + 1) * sizeof *platform <= size && !platform; i++)
        if (thing->platformArray[i].platformType == platformArm64NativeEntryPoint)
            platform = &thing->platformArray[i];
    if (!platform)
        return NULL;
    struct component *component = calloc(1, sizeof *component);
    component->is = thing->cd;
    component->is.componentFlags = (UInt32)platform->componentFlags;
    component->is.componentFlagsMask = 0;
    component->file = *file;
    component->has_file = true;
    component->code_at = platform->component;
    component->name_at = thing->componentName;
    component->info_at = thing->componentInfo;
    component->icon_at = thing->componentIcon;
    component->version = thing->componentVersion;
    component->wants_register = component->is.componentFlags & cmpWantsRegisterMessage;
    component->wants_unregister = thing->componentRegisterFlags & componentWantsUnregister;
    bool wanted = !only;
    for (UInt32 i = 0; i < count && !wanted; i++)
        wanted = matches(component, &only[i]);
    if (!wanted || (thing->componentRegisterFlags & componentDoAutoVersion && !is_newer(component, thing->componentRegisterFlags))) {
        free(component);
        return NULL;
    }
    return put_in(component, global & registerComponentAfterExisting);
}

Component
RegisterComponentResource(ComponentResourceHandle cr, SInt16 global)
{
    FSRef file;
    return cr && !_FinchResourceFileRef(HomeResFile((Handle)cr), &file) ? (Component)register_resource(cr, &file, global, NULL, 0) : NULL;
}

static SInt32
register_file(ResFileRefNum number, SInt16 global, const ComponentDescription *only, UInt32 count)
{
    FSRef file;
    ResFileRefNum before = CurResFile();
    if (_FinchResourceFileRef(number, &file))
        return 0;
    UseResFile(number);
    SInt32 registered = 0;
    ResourceCount things = Count1Resources('thng');
    for (ResourceCount i = 1; i <= things; i++) {
        UseResFile(number);
        registered += register_resource((ComponentResourceHandle)Get1IndResource('thng', (ResourceIndex)i), &file, global, only, count) != NULL;
    }
    UseResFile(before);
    return registered;
}

SInt32 RegisterComponentResourceFile(SInt16 resRefNum, SInt16 global) { return register_file(resRefNum, global, NULL, 0); }

/* All of a bundle's, or those that are described. */
OSErr
RegisterComponentFileRefEntries(const FSRef *ref, SInt16 global, const ComponentDescription *toRegister, UInt32 registerCount)
{
    CFURLRef url = ref ? CFURLCreateFromFSRef(NULL, ref) : NULL;
    if (!url)
        return paramErr;
    CFBundleRef bundle = CFURLHasDirectoryPath(url) ? CFBundleCreate(NULL, url) : NULL;
    CFRelease(url);
    if (!bundle)
        return noErr; /* (nothing is registered of a plain file, as on macOS) */
    CFBundleRefNum files[2] = {-1, -1};
    ResFileRefNum before = CurResFile();
    CFBundleOpenBundleResourceFiles(bundle, &files[0], &files[1]);
    for (int i = 0; i < 2; i++) {
        if (files[i] > 0) {
            register_file((ResFileRefNum)files[i], global, toRegister, registerCount);
            CFBundleCloseBundleResourceMap(bundle, files[i]);
        }
    }
    UseResFile(before);
    CFRelease(bundle);
    return noErr;
}

OSErr RegisterComponentFileRef(const FSRef *ref, SInt16 global) { return RegisterComponentFileRefEntries(ref, global, NULL, 0); }

OSErr
OpenAComponentResFile(Component aComponent, ResFileRefNum *resRef)
{
    pthread_mutex_lock(&lock);
    struct component *component = component_of(aComponent);
    pthread_mutex_unlock(&lock);
    if (resRef)
        *resRef = -1;
    if (!component || !component->has_file || !resRef)
        return paramErr;
    HFSUniStr255 fork;
    OSErr error = FSOpenResourceFile(&component->file, 0, NULL, fsRdPerm, resRef);
    if (error && !FSGetResourceForkName(&fork))
        error = FSOpenResourceFile(&component->file, fork.length, fork.unicode, fsRdPerm, resRef);
    return error;
}

ResFileRefNum
OpenComponentResFile(Component aComponent)
{
    ResFileRefNum file = -1;
    OpenAComponentResFile(aComponent, &file);
    return file;
}

OSErr
CloseComponentResFile(ResFileRefNum refnum)
{
    if (refnum <= 0)
        return noErr;
    CloseResFile(refnum);
    return ResError();
}

/* (the handle is the caller's own) */
OSErr
GetComponentResource(Component aComponent, OSType resType, SInt16 resID, Handle *theResource)
{
    ResFileRefNum file = -1, before = CurResFile();
    if (!theResource)
        return paramErr;
    *theResource = NULL;
    if (OpenAComponentResFile(aComponent, &file))
        return resNotFound;
    UseResFile(file);
    Handle found = Get1Resource(resType, resID);
    if (found) {
        DetachResource(found);
        *theResource = found;
    }
    UseResFile(before);
    CloseComponentResFile(file);
    return found ? noErr : resNotFound;
}

OSErr
GetComponentIndString(Component aComponent, Str255 theString, SInt16 strListID, SInt16 index)
{
    Handle list = NULL;
    OSErr error = GetComponentResource(aComponent, 'STR#', strListID, &list);
    if (error)
        return error;
    const UInt8 *p = (const UInt8 *)*list, *end = p + GetHandleSize(list);
    int count = end - p >= 2 ? *(const UInt16 *)p : 0;
    theString[0] = 0; /* (what the list hasn't is empty) */
    p += 2;
    for (int i = 1; i <= count && p < end && p + 1 + *p <= end; i++, p += 1 + *p) {
        if (i == index) {
            memcpy(theString, p, 1 + (size_t)*p);
            break;
        }
    }
    DisposeHandle(list);
    return error;
}

/* Public resources were QuickTime's: no component of Finch's has a map of them ('thnr'), and one isn't read. */
OSErr
GetComponentPublicResource(Component aComponent, OSType resourceType, SInt16 resourceID, Handle *theResource)
{
    (void)aComponent, (void)resourceType, (void)resourceID;
    if (theResource)
        *theResource = NULL;
    return resNotFound;
}

OSErr
GetComponentPublicIndString(Component aComponent, Str255 theString, SInt16 strListID, SInt16 index)
{
    (void)aComponent, (void)theString, (void)strListID, (void)index;
    return resNotFound;
}

OSErr
GetComponentPublicResourceList(OSType resourceType, SInt16 resourceID, SInt32 flags, ComponentDescription *cd, GetMissingComponentResourceUPP missingProc, void *refCon, void *atomContainerPtr)
{
    (void)resourceType, (void)resourceID, (void)flags, (void)cd, (void)missingProc, (void)refCon, (void)atomContainerPtr;
    return paramErr; /* (the list is made in a QuickTime atom container, and there's no QuickTime) */
}
