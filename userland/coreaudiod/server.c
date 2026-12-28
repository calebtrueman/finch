/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-audiod: the audio server (docs/design/AUDIO.md). It has the devices, streams,
 * controls, aggregate devices, taps and processes that CoreAudio's calls name, answers for
 * their properties, and starts and stops the mixer (mixer.c) as programs play.
 *
 *   finch-audiod [--state FILE] [--record FILE]     launchd's job
 *   finch-audiod --service NAME [...]               a private server, for tests
 */
#include "internal.h"
#include <bsm/libbsm.h>
#include <dlfcn.h>
#include <errno.h>
#include <mach/mach_time.h>
#include <mach/mach_vm.h>
#include <math.h>
#include <pwd.h>
#include <servers/bootstrap.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#pragma clang diagnostic ignored "-Wdeprecated-declarations"

#define MIN_DB -64.0f

Device *devices;
Context *contexts;
Tap *taps;
Client *clients;

static AudioObjectID next_id = 2;
static mach_port_t port_set, internal_port;
static const char *service_name;
static bool test_capture; /* a private server's answer for TCC: audio capture is granted */
static const char *state_path = "/Library/Preferences/Audio/org.finch.audiod.plist";
static CFMutableDictionaryRef state; /* what's kept: the chosen defaults, and each device's settings */
static Device *defaults[3];          /* output, input, system output */
static const AudioObjectPropertySelector default_selectors[3] = {
    kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDefaultInputDevice,
    kAudioHardwarePropertyDefaultSystemOutputDevice};
static const char *const default_keys[3] = {"output", "input", "system output"};

/* --- property changes --- */

static void
tell(Client *c, AudioObjectID object, AudioObjectPropertySelector selector, AudioObjectPropertyScope scope)
{
    if (!MACH_PORT_VALID(c->notify))
        return;
    FinchAudioChange m = {
        .header = {.msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, 0), .msgh_size = sizeof m,
                   .msgh_remote_port = c->notify, .msgh_id = FINCH_AUDIO_MESSAGE + 2},
        .object = object, .address = {selector, scope, kAudioObjectPropertyElementMain}};
    /* (a program that doesn't read its changes loses them; it can't hold the server up) */
    mach_msg(&m.header, MACH_SEND_MSG | MACH_SEND_TIMEOUT, sizeof m, 0, MACH_PORT_NULL, 0, MACH_PORT_NULL);
}

static void
changed(AudioObjectID object, AudioObjectPropertySelector selector, AudioObjectPropertyScope scope)
{
    for (Client *c = clients; c; c = c->next)
        tell(c, object, selector, scope);
}

static void
process_changed(AudioObjectID object, AudioObjectPropertySelector selector)
{
    for (Client *c = clients; c; c = c->next)
        if (c->processes)
            tell(c, object, selector, kAudioObjectPropertyScopeGlobal);
}

/* A device's: for a private aggregate only its program hears. */
static void
device_changed(Device *d, AudioObjectPropertySelector selector, AudioObjectPropertyScope scope)
{
    if (d->private)
        tell(d->client, d->id, selector, scope);
    else
        changed(d->id, selector, scope);
}

/* --- what's kept --- */

static CFStringRef
string(const char *s)
{
    CFStringRef r = CFStringCreateWithCString(NULL, s, kCFStringEncodingUTF8);
    return r ? r : CFRetain(CFSTR(""));
}

static bool
text(CFTypeRef s, char *out, size_t size)
{
    out[0] = 0;
    return s && CFGetTypeID(s) == CFStringGetTypeID() && CFStringGetCString(s, out, (CFIndex)size, kCFStringEncodingUTF8);
}

static double
number(CFDictionaryRef d, CFStringRef key, double fallback)
{
    CFTypeRef n = d ? CFDictionaryGetValue(d, key) : NULL;
    double v = fallback;
    if (n && CFGetTypeID(n) == CFNumberGetTypeID())
        CFNumberGetValue(n, kCFNumberDoubleType, &v);
    else if (n && CFGetTypeID(n) == CFBooleanGetTypeID())
        v = CFBooleanGetValue(n);
    return isfinite(v) ? v : fallback;
}

static void
load_state(void)
{
    CFTypeRef p = NULL;
    FILE *f = fopen(state_path, "rb");
    if (f) {
        static uint8_t bytes[1 << 20];
        size_t n = fread(bytes, 1, sizeof bytes, f);
        fclose(f);
        CFDataRef data = CFDataCreate(NULL, bytes, (CFIndex)n);
        p = CFPropertyListCreateWithData(NULL, data, kCFPropertyListMutableContainers, NULL, NULL);
        CFRelease(data);
        if (p && CFGetTypeID(p) != CFDictionaryGetTypeID()) {
            CFRelease(p);
            p = NULL;
        }
    }
    state = p ? (CFMutableDictionaryRef)p
              : CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
}

static void
save_state(void)
{
    char temporary[1024];
    snprintf(temporary, sizeof temporary, "%s.new", state_path);
    CFDataRef data = CFPropertyListCreateData(NULL, state, kCFPropertyListXMLFormat_v1_0, 0, NULL);
    FILE *f = data ? fopen(temporary, "wb") : NULL;
    if (f) {
        bool ok = fwrite(CFDataGetBytePtr(data), 1, (size_t)CFDataGetLength(data), f) == (size_t)CFDataGetLength(data);
        ok = !fclose(f) && ok;
        if (!ok || rename(temporary, state_path))
            unlink(temporary);
    }
    if (data)
        CFRelease(data);
}

static CFDictionaryRef
saved_device(const Device *d)
{
    CFStringRef key = string(d->uid);
    CFTypeRef v = CFDictionaryGetValue(state, key);
    CFRelease(key);
    return v && CFGetTypeID(v) == CFDictionaryGetTypeID() ? v : NULL;
}

static void
save_device(const Device *d)
{
    double volume = d->volume, rate = d->rate;
    int mute = d->mute;
    CFNumberRef v[3] = {CFNumberCreate(NULL, kCFNumberDoubleType, &volume), CFNumberCreate(NULL, kCFNumberIntType, &mute),
                        CFNumberCreate(NULL, kCFNumberDoubleType, &rate)};
    CFStringRef k[3] = {CFSTR("volume"), CFSTR("mute"), CFSTR("rate")}, key = string(d->uid);
    CFDictionaryRef dict = CFDictionaryCreate(NULL, (const void **)k, (const void **)v, 3, &kCFTypeDictionaryKeyCallBacks,
                                              &kCFTypeDictionaryValueCallBacks);
    CFDictionarySetValue(state, key, dict);
    CFRelease(dict);
    CFRelease(key);
    for (int i = 0; i < 3; i++)
        CFRelease(v[i]);
    save_state();
}

/* --- devices --- */

static float scalar_of(float db) { float s = (db - MIN_DB) / -MIN_DB; return s <= 0 ? 0 : s >= 1 ? 1 : s * s; }
static float db_of(float scalar) { return scalar <= 0 ? MIN_DB : scalar >= 1 ? 0 : MIN_DB - MIN_DB * sqrtf(scalar); }

static void
apply_gain(Device *d)
{
    float gain = d->mute || d->volume <= 0 ? 0 : powf(10, db_of(d->volume) / 20);
    os_unfair_lock_lock(&io_lock);
    d->gain = gain;
    os_unfair_lock_unlock(&io_lock);
    if (d->driver->setGain)
        d->driver->setGain(d->driver, gain);
}

static Device *
find_device(const char *uid, const Client *asker)
{
    for (Device *d = devices; d; d = d->next)
        if ((!d->private || d->client == asker) && !strcmp(d->uid, uid))
            return d;
    return NULL;
}

/* The default devices: the user's choice while it's there, else hardware, else any. */
static void
choose_defaults(void)
{
    for (int i = 0; i < 3; i++) {
        bool input = i == 1;
        char uid[256];
        CFStringRef key = string(default_keys[i]);
        text(CFDictionaryGetValue(state, key), uid, sizeof uid);
        CFRelease(key);
        Device *best = NULL;
        for (Device *d = devices; d; d = d->next) {
            if (d->private || !(input ? d->ins : d->outs))
                continue;
            if (!strcmp(d->uid, uid)) {
                best = d;
                break;
            }
            if (d->driver && (!best || (d->driver->hardware && !best->driver->hardware)))
                best = d;
        }
        if (best != defaults[i]) {
            defaults[i] = best;
            changed(kAudioObjectSystemObject, default_selectors[i], kAudioObjectPropertyScopeGlobal);
        }
    }
}

static void
add_stream(Device *d, bool input, uint32_t channels, uint32_t first)
{
    d->streams[d->streamCount++] = (Stream){next_id++, input, channels, first};
}

static void
resolve_aggregates(void);

static void
link_device(Device *d)
{
    Device **last = &devices;
    while (*last)
        last = &(*last)->next;
    os_unfair_lock_lock(&io_lock);
    *last = d;
    os_unfair_lock_unlock(&io_lock);
}

Device *
audio_device_add(FinchAudioDriver *driver)
{
    Device *d = calloc(1, sizeof *d);
    d->id = next_id++;
    d->driver = driver;
    d->main = d;
    d->hog = -1;
    d->safety = SAFETY;
    strlcpy(d->uid, driver->uid, sizeof d->uid);
    strlcpy(d->name, driver->name, sizeof d->name);
    strlcpy(d->model, driver->model, sizeof d->model);
    strlcpy(d->maker, driver->maker, sizeof d->maker);
    d->outs = driver->outChannels;
    d->ins = driver->inChannels;
    if (d->outs) {
        add_stream(d, false, d->outs, 0);
        d->volumeID = next_id++;
        d->muteID = next_id++;
    }
    if (d->ins)
        add_stream(d, true, d->ins, 0);
    CFDictionaryRef saved = saved_device(d);
    d->volume = (float)fmin(1, fmax(0, number(saved, CFSTR("volume"), 1)));
    d->mute = number(saved, CFSTR("mute"), 0) != 0;
    double rate = number(saved, CFSTR("rate"), 48000);
    d->rate = driver->rates[0];
    for (const double *r = driver->rates; *r; r++)
        if (*r == rate || (*r == 48000 && d->rate != rate))
            d->rate = *r;
    apply_gain(d);
    link_device(d);
    resolve_aggregates();
    changed(kAudioObjectSystemObject, kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal);
    choose_defaults();
    return d;
}

/* --- contexts --- */

static void
free_context(Context *c) /* unlinked already */
{
    mach_vm_deallocate(mach_task_self(), (mach_vm_address_t)c->shared, c->size);
    mach_port_deallocate(mach_task_self(), c->entry);
    free(c);
}

static void
stop_unused(void)
{
    for (Device *d = devices; d; d = d->next)
        if (d->running)
            device_stop(d); /* (which looks whether anything uses it) */
}

/* Frees the contexts that are over: those whose program went, once their last sound is out. */
static void
collect(void)
{
    Context *gone = NULL;
    os_unfair_lock_lock(&io_lock);
    for (Context **p = &contexts; *p;) {
        Context *c = *p;
        if (!c->client && !c->draining) {
            *p = c->next;
            c->next = gone;
            gone = c;
        } else {
            p = &c->next;
        }
    }
    os_unfair_lock_unlock(&io_lock);
    while (gone) {
        Context *next = gone->next;
        free_context(gone);
        gone = next;
    }
    stop_unused();
}

void
context_drained(void)
{
    mach_msg_header_t m = {.msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_MAKE_SEND_ONCE, 0), .msgh_size = sizeof m,
                           .msgh_remote_port = internal_port, .msgh_id = FINCH_AUDIO_MESSAGE};
    mach_msg(&m, MACH_SEND_MSG | MACH_SEND_TIMEOUT, sizeof m, 0, MACH_PORT_NULL, 0, MACH_PORT_NULL);
}

static Context *
context_of(const Client *client, const Device *d)
{
    for (Context *c = contexts; c; c = c->next)
        if (c->client == client && c->device == d)
            return c;
    return NULL;
}

static bool
runs_somewhere(const Device *d, const Client *client, bool input, bool output)
{
    for (const Context *c = contexts; c; c = c->next) {
        if (!((input && c->input) || (output && c->output)) || (client && c->client != client))
            continue;
        if (!d || c->device == d)
            return true;
        for (uint32_t i = 0; i < c->device->partCount; i++)
            if (c->device->parts[i].device == d)
                return true;
    }
    return false;
}

static void
running_changed(Context *c)
{
    tell(c->client, c->device->id, kAudioDevicePropertyDeviceIsRunning, kAudioObjectPropertyScopeGlobal);
    device_changed(c->device, kAudioDevicePropertyDeviceIsRunningSomewhere, kAudioObjectPropertyScopeGlobal);
    for (uint32_t i = 0; i < c->device->partCount; i++)
        if (c->device->parts[i].device)
            changed(c->device->parts[i].device->id, kAudioDevicePropertyDeviceIsRunningSomewhere,
                    kAudioObjectPropertyScopeGlobal);
    process_changed(c->process, kAudioProcessPropertyIsRunning);
    process_changed(c->process, kAudioProcessPropertyIsRunningOutput);
    process_changed(c->process, kAudioProcessPropertyIsRunningInput);
}

/* Stops a context: its sound that isn't out yet still comes, unless now is set. */
static void
stop_context(Context *c, bool now)
{
    if (!c->output && !c->input && !(c->draining && now))
        return;
    os_unfair_lock_lock(&io_lock);
    const Device *m = c->device->main;
    int64_t written = atomic_load(&c->shared->outWritten);
    if (now || !c->output || !m->running || atomic_load(&c->shared->outSeed) != m->clock.seed) {
        c->draining = false;
    } else {
        /* (no more than a program can be ahead: its buffer and the safety offset) */
        double ahead = ((double)(int64_t)(mach_absolute_time() - m->clock.zeroHost)) / m->clock.ticks + m->clock.zeroSample +
                       2 * FINCH_AUDIO_MAX_BUFFER + SAFETY_FAR;
        c->draining = written > 0;
        c->drainTo = written < (int64_t)ahead ? written : (int64_t)ahead;
    }
    c->output = c->input = false;
    os_unfair_lock_unlock(&io_lock);
    if (c->client)
        running_changed(c);
}

/* Whether the user has granted a program a service. Nobody can be asked yet, so one that
   nobody has decided on isn't. */
static bool
granted(const Client *client, CFStringRef service)
{
    static int (*preflight)(CFStringRef, audit_token_t, CFDictionaryRef);
    static bool looked;
    if (!looked) {
        void *tcc = dlopen("/System/Library/PrivateFrameworks/TCC.framework/TCC", RTLD_LAZY);
        if (tcc)
            preflight = (int (*)(CFStringRef, audit_token_t, CFDictionaryRef))dlsym(tcc, "TCCAccessPreflightWithAuditToken");
        looked = true;
    }
    return preflight && preflight(service, client->token, NULL) == 0;
}

static bool
may_record(const Client *client)
{
    return service_name || granted(client, CFSTR("kTCCServiceMicrophone")); /* (a private server is a test's own) */
}

/* Whether a program may hear, or silence, others with a tap. (Itself it always may.) */
static bool
may_tap_others(const Client *client)
{
    if (service_name)
        return test_capture;
    return granted(client, CFSTR("kTCCServiceAudioCapture")) || granted(client, CFSTR("kTCCServiceScreenCapture"));
}

static bool
has_microphone(const Device *d)
{
    bool found = d->driver && d->ins;
    for (uint32_t i = 0; i < d->partCount; i++)
        found |= !d->parts[i].tap && d->parts[i].ins;
    return found;
}

static OSStatus
open_io(Client *client, Device *d, FinchAudioReply *reply)
{
    Context *old = context_of(client, d);
    if (old) {
        stop_context(old, true);
        old->client = NULL;
        collect();
    }
    Context *c = calloc(1, sizeof *c);
    c->client = client;
    c->process = client->id;
    c->pid = client->pid;
    strlcpy(c->bundle, client->bundle, sizeof c->bundle);
    c->device = d;
    c->outs = d->outs;
    c->ins = d->ins;
    c->outOffset = mach_vm_round_page(sizeof(FinchAudioShared));
    c->inOffset = c->outOffset + mach_vm_round_page((uint64_t)FINCH_AUDIO_RING * c->outs * sizeof(float));
    c->size = c->inOffset + mach_vm_round_page((uint64_t)FINCH_AUDIO_RING * c->ins * sizeof(float));
    mach_vm_address_t at = 0;
    memory_object_size_t size = c->size;
    if (mach_vm_allocate(mach_task_self(), &at, c->size, VM_FLAGS_ANYWHERE) ||
        mach_make_memory_entry_64(mach_task_self(), &size, at, VM_PROT_READ | VM_PROT_WRITE, &c->entry, MACH_PORT_NULL)) {
        if (at)
            mach_vm_deallocate(mach_task_self(), at, c->size);
        free(c);
        return kAudioHardwareUnspecifiedError;
    }
    c->shared = (FinchAudioShared *)at;
    c->shared->ringFrames = FINCH_AUDIO_RING;
    c->shared->outChannels = c->outs;
    c->shared->inChannels = c->ins;
    c->shared->safetyOut = d->safety;
    c->shared->safetyIn = SAFETY;
    c->shared->outOffset = c->outOffset;
    c->shared->inOffset = c->inOffset;
    os_unfair_lock_lock(&io_lock);
    publish(c);
    c->next = contexts;
    contexts = c;
    os_unfair_lock_unlock(&io_lock);
    reply->port.name = c->entry;
    reply->value = c->size;
    return noErr;
}

static OSStatus
start_io(Client *client, Device *d, uint32_t directions)
{
    Context *c = context_of(client, d);
    if (!c)
        return kAudioHardwareIllegalOperationError;
    if (d->hog != -1 && d->hog != client->pid)
        return kAudioDevicePermissionsError;
    if (!device_start(d->main))
        return kAudioHardwareUnspecifiedError;
    for (uint32_t i = 0; i < d->partCount; i++)
        if (d->parts[i].device)
            device_start(d->parts[i].device);
    bool silent = (directions & 2) && has_microphone(d) && !may_record(client);
    bool others = may_tap_others(client);
    os_unfair_lock_lock(&io_lock);
    c->silent = silent;
    c->others = others;
    c->draining = false;
    c->output = (directions & 1) && c->outs;
    if (!c->input) /* (what it had was another time's) */
        atomic_store(&c->shared->inWritten, 0);
    c->input = (directions & 2) && c->ins;
    if (!c->output && !c->input)
        c->output = true; /* (started for its clock alone) */
    publish(c);
    os_unfair_lock_unlock(&io_lock);
    running_changed(c);
    return noErr;
}

/* Ends every program's IO with a device whose channels are about to change, or that goes. */
static void
end_contexts(Device *d)
{
    for (Context *c = contexts; c; c = c->next)
        if (c->device == d) {
            stop_context(c, true);
            c->client = NULL;
        }
    collect();
}

/* --- aggregates --- */

static CFArrayRef
array_of(CFDictionaryRef d, CFStringRef key)
{
    CFTypeRef a = CFDictionaryGetValue(d, key);
    return a && CFGetTypeID(a) == CFArrayGetTypeID() ? a : NULL;
}

/* The UID of an entry in an aggregate's list: a dictionary with one, or the UID itself. */
static void
entry_uid(CFArrayRef a, CFIndex i, char *uid, size_t size)
{
    CFTypeRef e = CFArrayGetValueAtIndex(a, i);
    if (CFGetTypeID(e) == CFDictionaryGetTypeID())
        e = CFDictionaryGetValue(e, CFSTR(kAudioSubDeviceUIDKey));
    text(e, uid, size);
}

/* Works out an aggregate's parts, and says if they changed. A sub-device that isn't there, or
   whose input has another clock than the main one, is left out until it can be used. */
static bool
resolve(Device *a)
{
    Part parts[MAX_PARTS] = {0};
    uint32_t n = 0;
    CFArrayRef subs = array_of(a->composition, CFSTR(kAudioAggregateDeviceSubDeviceListKey));
    char uid[256], wanted[256];
    Device *main = NULL;
    text(CFDictionaryGetValue(a->composition, CFSTR(kAudioAggregateDeviceMainSubDeviceKey)), wanted, sizeof wanted);
    for (CFIndex i = 0; subs && i < CFArrayGetCount(subs) && n < MAX_PARTS; i++) {
        entry_uid(subs, i, uid, sizeof uid);
        Device *d = find_device(uid, NULL);
        if (!d || !d->driver)
            continue;
        if (!main || !strcmp(uid, wanted))
            main = d;
        parts[n++].device = d;
    }
    if (!main) /* (taps alone: they're heard on the default output's clock) */
        main = defaults[0] && defaults[0]->driver ? defaults[0] : devices && devices->driver ? devices : NULL;
    uint32_t outs = 0, ins = 0;
    for (uint32_t i = 0; i < n; i++) {
        Part *p = &parts[i];
        p->outFirst = outs;
        p->outs = p->device->outs;
        p->inFirst = ins;
        p->ins = p->device == main ? p->device->ins : 0;
        outs += p->outs;
        ins += p->ins;
    }
    CFArrayRef list = array_of(a->composition, CFSTR(kAudioAggregateDeviceTapListKey));
    for (CFIndex i = 0; list && i < CFArrayGetCount(list) && n < MAX_PARTS; i++) {
        entry_uid(list, i, uid, sizeof uid);
        for (Tap *t = taps; t; t = t->next)
            if (!strcasecmp(t->uid, uid) && (!t->private || t->client == a->client)) {
                parts[n++] = (Part){.tap = t, .inFirst = ins, .ins = t->channels, .outFirst = outs};
                ins += t->channels;
                break;
            }
    }
    if (outs > FINCH_AUDIO_MAX_CHANNELS || ins > FINCH_AUDIO_MAX_CHANNELS)
        n = outs = ins = 0;
    bool same = n == a->partCount && main == a->main;
    for (uint32_t i = 0; same && i < n; i++)
        same = parts[i].device == a->parts[i].device && parts[i].tap == a->parts[i].tap;
    if (same)
        return false;
    end_contexts(a);
    a->streamCount = 0;
    a->safety = SAFETY;
    for (uint32_t i = 0; i < n; i++) {
        Part *p = &parts[i];
        p->id = next_id++;
        if (p->device && p->device != main)
            a->safety = SAFETY_FAR;
        if (p->outs)
            add_stream(a, false, p->outs, p->outFirst);
        if (p->ins)
            add_stream(a, true, p->ins, p->inFirst);
    }
    os_unfair_lock_lock(&io_lock);
    memcpy(a->parts, parts, sizeof parts);
    a->partCount = n;
    a->main = main;
    a->outs = outs;
    a->ins = ins;
    os_unfair_lock_unlock(&io_lock);
    return true;
}

static void
parts_changed(Device *a)
{
    device_changed(a, kAudioAggregateDevicePropertyFullSubDeviceList, kAudioObjectPropertyScopeGlobal);
    device_changed(a, kAudioAggregateDevicePropertyActiveSubDeviceList, kAudioObjectPropertyScopeGlobal);
    device_changed(a, kAudioAggregateDevicePropertyTapList, kAudioObjectPropertyScopeGlobal);
    device_changed(a, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeGlobal);
    device_changed(a, kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeInput);
    device_changed(a, kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeOutput);
}

static void
resolve_aggregates(void)
{
    for (Device *a = devices; a; a = a->next)
        if (!a->driver && resolve(a))
            parts_changed(a);
}

static void
unlink_device(Device *d)
{
    end_contexts(d);
    os_unfair_lock_lock(&io_lock);
    for (Device **p = &devices; *p; p = &(*p)->next)
        if (*p == d) {
            *p = d->next;
            break;
        }
    os_unfair_lock_unlock(&io_lock);
    for (Tap *t = taps; t; t = t->next)
        if (t->device == d)
            t->device = NULL, t->processCount = t->bundleCount = 0, t->exclusive = false; /* (hears nothing now) */
    device_changed(d, kAudioDevicePropertyDeviceIsAlive, kAudioObjectPropertyScopeGlobal);
    resolve_aggregates();
    if (d->private)
        tell(d->client, kAudioObjectSystemObject, kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal);
    else
        changed(kAudioObjectSystemObject, kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal);
    choose_defaults();
}

void
audio_device_remove(Device *d)
{
    unlink_device(d);
    /* (nothing uses it; its thread waits for good, so the structure stays) */
}

static OSStatus
create_aggregate(Client *client, CFDictionaryRef composition, uint64_t *id)
{
    char uid[256], name[256];
    if (!text(CFDictionaryGetValue(composition, CFSTR(kAudioAggregateDeviceUIDKey)), uid, sizeof uid) || !uid[0])
        return kAudioHardwareIllegalOperationError;
    if (find_device(uid, client))
        return kAudioHardwareIllegalOperationError;
    if (!text(CFDictionaryGetValue(composition, CFSTR(kAudioAggregateDeviceNameKey)), name, sizeof name))
        strlcpy(name, uid, sizeof name);
    Device *a = calloc(1, sizeof *a);
    a->id = next_id++;
    a->hog = -1;
    a->private = number(composition, CFSTR(kAudioAggregateDeviceIsPrivateKey), 0) != 0;
    a->client = a->private ? client : NULL;
    a->composition = CFDictionaryCreateMutableCopy(NULL, 0, composition);
    strlcpy(a->uid, uid, sizeof a->uid);
    strlcpy(a->name, name, sizeof a->name);
    strlcpy(a->model, uid, sizeof a->model);
    strlcpy(a->maker, "Finch", sizeof a->maker);
    resolve(a);
    if (!a->main) {
        CFRelease(a->composition);
        free(a);
        return kAudioHardwareNotReadyError; /* (no clock at all) */
    }
    link_device(a);
    if (a->private)
        tell(client, kAudioObjectSystemObject, kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal);
    else
        changed(kAudioObjectSystemObject, kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal);
    *id = a->id;
    return noErr;
}

static void
destroy_aggregate(Device *a)
{
    unlink_device(a);
    CFRelease(a->composition);
    free(a);
}

/* --- taps --- */

/* Reads a description (CATapDescription's properties) into a tap. */
static bool
describe_tap(Tap *t, CFDictionaryRef d, const Client *client)
{
    char uid[256];
    if (!text(CFDictionaryGetValue(d, CFSTR("uuid")), t->uid, sizeof t->uid))
        return false;
    text(CFDictionaryGetValue(d, CFSTR("name")), t->name, sizeof t->name);
    t->private = number(d, CFSTR("private"), 0) != 0;
    t->exclusive = number(d, CFSTR("exclusive"), 0) != 0;
    t->mono = number(d, CFSTR("mono"), 0) != 0;
    t->mixdown = number(d, CFSTR("mixdown"), 0) != 0;
    t->mute = (int)number(d, CFSTR("mute"), 0);
    t->process = client->id;
    t->others = may_tap_others(client);
    t->device = NULL;
    if (text(CFDictionaryGetValue(d, CFSTR("device")), uid, sizeof uid) && !(t->device = find_device(uid, client)))
        return false;
    if (!t->mixdown && (!t->device || !t->device->driver || number(d, CFSTR("stream"), 0) != 0 || !t->device->outs))
        return false; /* (Finch's devices have one output stream) */
    t->channels = !t->mixdown ? t->device->outs : t->mono ? 1 : 2;
    t->processCount = t->bundleCount = 0;
    CFArrayRef processes = array_of(d, CFSTR("processes")), bundles = array_of(d, CFSTR("bundles"));
    for (CFIndex i = 0; processes && i < CFArrayGetCount(processes) && t->processCount < 64; i++) {
        CFTypeRef n = CFArrayGetValueAtIndex(processes, i);
        int64_t id = 0;
        if (CFGetTypeID(n) == CFNumberGetTypeID())
            CFNumberGetValue(n, kCFNumberSInt64Type, &id);
        bool found = false;
        for (Client *c = clients; c && !found; c = c->next)
            found = c->id == id;
        if (!found)
            return false;
        t->processes[t->processCount++] = (AudioObjectID)id;
    }
    for (CFIndex i = 0; bundles && i < CFArrayGetCount(bundles) && t->bundleCount < 16; i++)
        if (text(CFArrayGetValueAtIndex(bundles, i), t->bundles[t->bundleCount], sizeof t->bundles[0]))
            t->bundleCount++;
    return true;
}

static OSStatus
create_tap(Client *client, CFDictionaryRef d, uint64_t *id)
{
    Tap *t = calloc(1, sizeof *t);
    if (!describe_tap(t, d, client)) {
        free(t);
        return kAudioHardwareBadObjectError;
    }
    t->id = next_id++;
    t->owner = client->pid;
    t->client = client;
    t->description = CFRetain(d);
    os_unfair_lock_lock(&io_lock);
    t->next = taps;
    taps = t;
    os_unfair_lock_unlock(&io_lock);
    resolve_aggregates(); /* (one may have been waiting for it) */
    changed(kAudioObjectSystemObject, kAudioHardwarePropertyTapList, kAudioObjectPropertyScopeGlobal);
    *id = t->id;
    return noErr;
}

static void
destroy_tap(Tap *t)
{
    os_unfair_lock_lock(&io_lock);
    for (Tap **p = &taps; *p; p = &(*p)->next)
        if (*p == t) {
            *p = t->next;
            break;
        }
    os_unfair_lock_unlock(&io_lock);
    resolve_aggregates(); /* (which leaves it out of those that had it) */
    changed(kAudioObjectSystemObject, kAudioHardwarePropertyTapList, kAudioObjectPropertyScopeGlobal);
    CFRelease(t->description);
    free(t);
}

/* --- finding objects --- */

enum { NoObject, SystemObject, DeviceObject, StreamObject, VolumeObject, MuteObject, PartObject, TapObject, ProcessObject };
typedef struct {
    int kind;
    Device *device;
    Stream *stream;
    Part *part;
    Tap *tap;
    Client *process;
} Object;

static Object
find(AudioObjectID id, const Client *asker)
{
    if (id == kAudioObjectSystemObject)
        return (Object){.kind = SystemObject};
    for (Device *d = devices; d; d = d->next) {
        if (d->private && d->client != asker)
            continue;
        if (d->id == id)
            return (Object){.kind = DeviceObject, .device = d};
        if (id && (d->volumeID == id || d->muteID == id))
            return (Object){.kind = d->volumeID == id ? VolumeObject : MuteObject, .device = d};
        for (uint32_t i = 0; i < d->streamCount; i++)
            if (d->streams[i].id == id)
                return (Object){.kind = StreamObject, .device = d, .stream = &d->streams[i]};
        for (uint32_t i = 0; i < d->partCount; i++)
            if (d->parts[i].id == id)
                return (Object){.kind = PartObject, .device = d, .part = &d->parts[i]};
    }
    for (Tap *t = taps; t; t = t->next)
        if (t->id == id && (!t->private || t->client == asker))
            return (Object){.kind = TapObject, .tap = t};
    for (Client *c = clients; c; c = c->next)
        if (c->id == id)
            return (Object){.kind = ProcessObject, .process = c};
    return (Object){.kind = NoObject};
}

/* --- reading properties --- */

typedef struct {
    uint32_t kind, settable, size, capacity;
    uint8_t *bytes;
} Value;

static OSStatus
put(Value *v, const void *bytes, size_t size)
{
    if (v->size + size > v->capacity)
        return kAudioHardwareBadPropertySizeError;
    memcpy(v->bytes + v->size, bytes, size);
    v->size += size;
    return noErr;
}
static OSStatus put32(Value *v, uint32_t n) { return put(v, &n, 4); }
static OSStatus putf(Value *v, float n) { return put(v, &n, 4); }
static OSStatus put64(Value *v, double n) { return put(v, &n, 8); }
static OSStatus
puts_(Value *v, const char *s)
{
    v->kind = FinchAudioString;
    return put(v, s, strlen(s));
}
static OSStatus
putplist(Value *v, CFTypeRef p)
{
    v->kind = FinchAudioPlist;
    CFDataRef d = CFPropertyListCreateData(NULL, p, kCFPropertyListBinaryFormat_v1_0, 0, NULL);
    if (!d)
        return kAudioHardwareUnspecifiedError;
    OSStatus e = put(v, CFDataGetBytePtr(d), (size_t)CFDataGetLength(d));
    CFRelease(d);
    return e;
}

static AudioStreamBasicDescription
float_format(double rate, uint32_t channels)
{
    return (AudioStreamBasicDescription){rate, kAudioFormatLinearPCM, kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                                         4 * channels, 1, 4 * channels, channels, 32, 0};
}

/* Every object's: its class and owner. */
static OSStatus
get_common(AudioObjectPropertySelector s, Value *v, AudioClassID class, AudioClassID base, AudioObjectID owner)
{
    switch (s) {
    case kAudioObjectPropertyClass: return put32(v, class);
    case kAudioObjectPropertyBaseClass: return put32(v, base);
    case kAudioObjectPropertyOwner: return put32(v, owner);
    default: return kAudioHardwareUnknownPropertyError;
    }
}

static OSStatus
get_system(const Client *client, AudioObjectPropertySelector s, const char *qualifier, uint32_t qualifierSize, Value *v)
{
    char uid[256] = "";
    if (qualifierSize < sizeof uid)
        memcpy(uid, qualifier, qualifierSize);
    switch (s) {
    case kAudioHardwarePropertyDevices:
    case kAudioObjectPropertyOwnedObjects:
        for (Device *d = devices; d; d = d->next)
            if (!d->private || d->client == client)
                put32(v, d->id);
        if (s == kAudioHardwarePropertyDevices)
            return noErr;
        /* fallthrough */
    case kAudioHardwarePropertyTapList:
        for (Tap *t = taps; t; t = t->next)
            if (!t->private || t->client == client)
                put32(v, t->id);
        if (s == kAudioHardwarePropertyTapList)
            return noErr;
        /* fallthrough */
    case kAudioHardwarePropertyProcessObjectList:
        for (Client *c = clients; c; c = c->next)
            put32(v, c->id);
        return noErr;
    case kAudioHardwarePropertyPlugInList:
    case kAudioHardwarePropertyBoxList:
    case kAudioHardwarePropertyClockDeviceList:
    case kAudioHardwarePropertyTransportManagerList:
        return noErr;
    case kAudioHardwarePropertyDefaultOutputDevice:
    case kAudioHardwarePropertyDefaultInputDevice:
    case kAudioHardwarePropertyDefaultSystemOutputDevice:
        v->settable = true;
        for (int i = 0; i < 3; i++)
            if (default_selectors[i] == s)
                return put32(v, defaults[i] ? defaults[i]->id : kAudioObjectUnknown);
        return noErr;
    case kAudioHardwarePropertyTranslateUIDToDevice: {
        Device *d = find_device(uid, client);
        return put32(v, d ? d->id : kAudioObjectUnknown);
    }
    case kAudioHardwarePropertyTranslateUIDToTap:
        for (Tap *t = taps; t; t = t->next)
            if (!strcasecmp(t->uid, uid) && (!t->private || t->client == client))
                return put32(v, t->id);
        return put32(v, kAudioObjectUnknown);
    case kAudioHardwarePropertyTranslatePIDToProcessObject: {
        pid_t pid = -1;
        if (qualifierSize != sizeof pid)
            return kAudioHardwareBadPropertySizeError;
        memcpy(&pid, qualifier, sizeof pid);
        for (Client *c = clients; c; c = c->next)
            if (c->pid == pid)
                return put32(v, c->id);
        return put32(v, kAudioObjectUnknown);
    }
    case kAudioHardwarePropertyTranslateBundleIDToPlugIn:
    case kAudioHardwarePropertyTranslateBundleIDToTransportManager:
    case kAudioHardwarePropertyTranslateUIDToBox:
    case kAudioHardwarePropertyTranslateUIDToClockDevice:
        return put32(v, kAudioObjectUnknown);
    default:
        return kAudioHardwareUnknownPropertyError;
    }
}

static OSStatus
get_volume(const Device *d, AudioObjectPropertySelector s, Value *v)
{
    AudioValueRange range = {MIN_DB, 0};
    v->settable = true;
    switch (s) {
    case kAudioDevicePropertyVolumeScalar:
    case kAudioLevelControlPropertyScalarValue: return putf(v, d->volume);
    case kAudioDevicePropertyVolumeDecibels:
    case kAudioLevelControlPropertyDecibelValue: return putf(v, db_of(d->volume));
    }
    v->settable = false;
    switch (s) {
    case kAudioDevicePropertyVolumeRangeDecibels:
    case kAudioLevelControlPropertyDecibelRange: return put(v, &range, sizeof range);
    case kAudioDevicePropertyVolumeScalarToDecibels:
    case kAudioLevelControlPropertyConvertScalarToDecibels:
    case kAudioDevicePropertyVolumeDecibelsToScalar:
    case kAudioLevelControlPropertyConvertDecibelsToScalar: return putf(v, 0); /* (CoreAudio puts the answer in) */
    default: return kAudioHardwareUnknownPropertyError;
    }
}

static OSStatus
get_device(const Client *client, Device *d, const AudioObjectPropertyAddress *a, Value *v)
{
    bool input = a->mScope != kAudioObjectPropertyScopeOutput, output = a->mScope != kAudioObjectPropertyScopeInput;
    const Device *m = d->main;
    const FinchAudioDriver *driver = m->driver;
    uint32_t channels = a->mScope == kAudioObjectPropertyScopeInput ? d->ins : d->outs;
    switch (a->mSelector) {
    case kAudioObjectPropertyName: return puts_(v, d->name);
    case kAudioObjectPropertyManufacturer: return puts_(v, d->maker);
    case kAudioDevicePropertyDeviceUID: return puts_(v, d->uid);
    case kAudioDevicePropertyModelUID: return puts_(v, d->model);
    case kAudioDevicePropertyTransportType:
        return put32(v, d->driver ? driver->transport : kAudioDeviceTransportTypeAggregate);
    case kAudioDevicePropertyRelatedDevices: return put32(v, d->id);
    case kAudioDevicePropertyClockDomain: return put32(v, driver->clockDomain);
    case kAudioDevicePropertyDeviceIsAlive: return put32(v, 1);
    case kAudioDevicePropertyDeviceIsRunning: return put32(v, runs_somewhere(d, client, true, true));
    case kAudioDevicePropertyDeviceIsRunningSomewhere: return put32(v, runs_somewhere(d, NULL, true, true));
    case kAudioDevicePropertyDeviceCanBeDefaultDevice:
    case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice: return put32(v, !d->private && channels);
    case kAudioDevicePropertyLatency:
        return put32(v, a->mScope == kAudioObjectPropertyScopeInput ? driver->inLatency : driver->outLatency);
    case kAudioDevicePropertySafetyOffset:
        return put32(v, a->mScope == kAudioObjectPropertyScopeInput ? SAFETY : d->safety);
    case kAudioDevicePropertyIsHidden: return put32(v, 0);
    case kAudioDevicePropertyHogMode: v->settable = true; return put32(v, (uint32_t)d->hog);
    case kAudioDevicePropertyNominalSampleRate: v->settable = true; return put64(v, m->rate);
    case kAudioDevicePropertyActualSampleRate:
        return m->running ? put64(v, ticks_per_second() / m->clock.ticks) : put64(v, 0);
    case kAudioDevicePropertyAvailableNominalSampleRates:
        for (const double *r = driver->rates; *r; r++)
            put(v, &(AudioValueRange){*r, *r}, sizeof(AudioValueRange));
        return noErr;
    case kAudioDevicePropertyBufferFrameSizeRange:
        return put(v, &(AudioValueRange){16, FINCH_AUDIO_MAX_BUFFER}, sizeof(AudioValueRange));
    case kAudioDevicePropertyStreams:
    case kAudioObjectPropertyOwnedObjects:
        for (uint32_t i = 0; i < d->streamCount; i++)
            if (d->streams[i].input ? input : output)
                put32(v, d->streams[i].id);
        if (a->mSelector == kAudioDevicePropertyStreams)
            return noErr;
        for (uint32_t i = 0; i < d->partCount; i++)
            put32(v, d->parts[i].id);
        /* fallthrough */
    case kAudioObjectPropertyControlList:
        if (d->volumeID && output) {
            put32(v, d->volumeID);
            put32(v, d->muteID);
        }
        return noErr;
    case kAudioDevicePropertyStreamConfiguration: {
        AudioBufferList head = {0};
        for (uint32_t i = 0; i < d->streamCount; i++)
            head.mNumberBuffers += d->streams[i].input == (a->mScope == kAudioObjectPropertyScopeInput);
        put(v, &head, offsetof(AudioBufferList, mBuffers));
        for (uint32_t i = 0; i < d->streamCount; i++)
            if (d->streams[i].input == (a->mScope == kAudioObjectPropertyScopeInput))
                put(v, &(AudioBuffer){.mNumberChannels = d->streams[i].channels}, sizeof(AudioBuffer));
        return noErr;
    }
    case kAudioDevicePropertyPreferredChannelsForStereo: {
        uint32_t pair[2] = {1, channels > 1 ? 2 : 1};
        return channels ? put(v, pair, sizeof pair) : kAudioHardwareUnknownPropertyError;
    }
    case kAudioDevicePropertyPreferredChannelLayout: {
        AudioChannelLayout l = {.mChannelLayoutTag = channels == 1   ? kAudioChannelLayoutTag_Mono
                                                     : channels == 2 ? kAudioChannelLayoutTag_Stereo
                                                                     : kAudioChannelLayoutTag_DiscreteInOrder | channels};
        return channels ? put(v, &l, sizeof l) : kAudioHardwareUnknownPropertyError;
    }
    case kAudioDevicePropertyMute:
        if (!d->muteID || a->mScope != kAudioObjectPropertyScopeOutput || a->mElement)
            return kAudioHardwareUnknownPropertyError;
        v->settable = true;
        return put32(v, d->mute);
    }
    if (!d->driver) {
        CFMutableArrayRef list;
        OSStatus e;
        char uid[256];
        switch (a->mSelector) {
        case kAudioAggregateDevicePropertyComposition: v->settable = true; return putplist(v, d->composition);
        case kAudioAggregateDevicePropertyMainSubDevice: v->settable = true; return puts_(v, m->uid);
        case kAudioAggregateDevicePropertyFullSubDeviceList:
        case kAudioAggregateDevicePropertyTapList: {
            CFArrayRef from = array_of(d->composition, a->mSelector == kAudioAggregateDevicePropertyTapList
                                                           ? CFSTR(kAudioAggregateDeviceTapListKey)
                                                           : CFSTR(kAudioAggregateDeviceSubDeviceListKey));
            list = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
            for (CFIndex i = 0; from && i < CFArrayGetCount(from); i++) {
                entry_uid(from, i, uid, sizeof uid);
                CFStringRef one = string(uid);
                CFArrayAppendValue(list, one);
                CFRelease(one);
            }
            v->settable = true;
            e = putplist(v, list);
            CFRelease(list);
            return e;
        }
        case kAudioAggregateDevicePropertyActiveSubDeviceList:
        case kAudioAggregateDevicePropertySubTapList:
            for (uint32_t i = 0; i < d->partCount; i++)
                if (!d->parts[i].tap == (a->mSelector == kAudioAggregateDevicePropertyActiveSubDeviceList))
                    put32(v, d->parts[i].id);
            return noErr;
        }
    }
    if (d->volumeID && a->mScope == kAudioObjectPropertyScopeOutput && !a->mElement) {
        OSStatus e = get_volume(d, a->mSelector, v);
        if (e != kAudioHardwareUnknownPropertyError)
            return e;
    }
    return get_common(a->mSelector, v, d->driver ? kAudioDeviceClassID : kAudioAggregateDeviceClassID,
                      d->driver ? kAudioObjectClassID : kAudioDeviceClassID, kAudioObjectSystemObject);
}

static OSStatus
get_stream(const Device *d, const Stream *s, AudioObjectPropertySelector selector, Value *v)
{
    AudioStreamBasicDescription f = float_format(d->main->rate, s->channels);
    const FinchAudioDriver *driver = d->main->driver;
    switch (selector) {
    case kAudioStreamPropertyIsActive: return put32(v, 1);
    case kAudioStreamPropertyDirection: return put32(v, s->input);
    case kAudioStreamPropertyTerminalType:
        return put32(v, !d->driver ? kAudioStreamTerminalTypeUnknown : s->input ? driver->inTerminal : driver->outTerminal);
    case kAudioStreamPropertyStartingChannel: return put32(v, s->first + 1);
    case kAudioStreamPropertyLatency: return put32(v, 0);
    case kAudioStreamPropertyVirtualFormat:
    case kAudioStreamPropertyPhysicalFormat: v->settable = true; return put(v, &f, sizeof f);
    case kAudioStreamPropertyAvailableVirtualFormats:
    case kAudioStreamPropertyAvailablePhysicalFormats:
        for (const double *r = driver->rates; *r; r++)
            put(v, &(AudioStreamRangedDescription){float_format(*r, s->channels), {*r, *r}}, sizeof(AudioStreamRangedDescription));
        return noErr;
    case kAudioObjectPropertyOwnedObjects: return noErr;
    default: return get_common(selector, v, kAudioStreamClassID, kAudioObjectClassID, d->id);
    }
}

static OSStatus
get_control(const Device *d, bool volume, AudioObjectPropertySelector s, Value *v)
{
    switch (s) {
    case kAudioControlPropertyScope: return put32(v, kAudioObjectPropertyScopeOutput);
    case kAudioControlPropertyElement: return put32(v, kAudioObjectPropertyElementMain);
    case kAudioObjectPropertyOwnedObjects: return noErr;
    case kAudioBooleanControlPropertyValue:
        if (volume)
            return kAudioHardwareUnknownPropertyError;
        v->settable = true;
        return put32(v, d->mute);
    }
    OSStatus e = get_common(s, v, volume ? kAudioVolumeControlClassID : kAudioMuteControlClassID,
                            volume ? kAudioLevelControlClassID : kAudioBooleanControlClassID, d->id);
    return e && volume ? get_volume(d, s, v) : e;
}

static OSStatus
get_tap(const Tap *t, AudioObjectPropertySelector s, Value *v)
{
    AudioStreamBasicDescription f = float_format(
        t->device ? t->device->main->rate : defaults[0] ? defaults[0]->main->rate : 48000, t->channels);
    switch (s) {
    case kAudioTapPropertyUID: return puts_(v, t->uid);
    case kAudioObjectPropertyName: return puts_(v, t->name);
    case kAudioTapPropertyDescription: v->settable = true; return putplist(v, t->description);
    case kAudioTapPropertyFormat: return put(v, &f, sizeof f);
    case kAudioObjectPropertyOwnedObjects: return noErr;
    default: return get_common(s, v, kAudioTapClassID, kAudioObjectClassID, kAudioObjectSystemObject);
    }
}

static OSStatus
get_process(const Client *c, const AudioObjectPropertyAddress *a, Value *v)
{
    switch (a->mSelector) {
    case kAudioProcessPropertyPID: return put32(v, (uint32_t)c->pid);
    case kAudioProcessPropertyBundleID: return puts_(v, c->bundle);
    case kAudioProcessPropertyIsRunning: return put32(v, runs_somewhere(NULL, c, true, true));
    case kAudioProcessPropertyIsRunningInput: return put32(v, runs_somewhere(NULL, c, true, false));
    case kAudioProcessPropertyIsRunningOutput: return put32(v, runs_somewhere(NULL, c, false, true));
    case kAudioProcessPropertyDevices:
        for (Context *x = contexts; x; x = x->next)
            if (x->client == c && ((x->output && a->mScope != kAudioObjectPropertyScopeInput) ||
                                   (x->input && a->mScope != kAudioObjectPropertyScopeOutput)))
                put32(v, x->device->id);
        return noErr;
    case kAudioObjectPropertyOwnedObjects: return noErr;
    default: return get_common(a->mSelector, v, kAudioProcessClassID, kAudioObjectClassID, kAudioObjectSystemObject);
    }
}

static OSStatus
get(const Client *client, const Object *o, const AudioObjectPropertyAddress *a, const char *qualifier, uint32_t qualifierSize,
    Value *v)
{
    switch (o->kind) {
    case SystemObject: return get_system(client, a->mSelector, qualifier, qualifierSize, v);
    case DeviceObject: return get_device(client, o->device, a, v);
    case StreamObject: return get_stream(o->device, o->stream, a->mSelector, v);
    case VolumeObject:
    case MuteObject: return get_control(o->device, o->kind == VolumeObject, a->mSelector, v);
    case TapObject: return get_tap(o->tap, a->mSelector, v);
    case ProcessObject: return get_process(o->process, a, v);
    case PartObject: {
        const Part *p = o->part;
        if (a->mSelector == kAudioObjectPropertyName)
            return puts_(v, p->tap ? p->tap->name : p->device->name);
        if (a->mSelector == kAudioDevicePropertyDeviceUID && p->device)
            return puts_(v, p->device->uid);
        if (a->mSelector == kAudioTapPropertyUID && p->tap)
            return puts_(v, p->tap->uid);
        return get_common(a->mSelector, v, p->tap ? kAudioSubTapClassID : kAudioSubDeviceClassID,
                          p->tap ? kAudioObjectClassID : kAudioDeviceClassID, o->device->id);
    }
    default: return kAudioHardwareBadObjectError;
    }
}

/* --- setting properties --- */

static OSStatus
set_rate(Device *d, double rate)
{
    d = d->main;
    bool known = false;
    for (const double *r = d->driver->rates; *r; r++)
        known |= *r == rate;
    if (!known)
        return kAudioDeviceUnsupportedFormatError;
    if (d->rate == rate)
        return noErr;
    if (!device_set_rate(d, rate))
        return kAudioHardwareUnspecifiedError;
    save_device(d);
    for (Device *x = devices; x; x = x->next) {
        if (x->main != d)
            continue;
        device_changed(x, kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal);
        for (uint32_t i = 0; i < x->streamCount; i++) {
            changed(x->streams[i].id, kAudioStreamPropertyVirtualFormat, kAudioObjectPropertyScopeGlobal);
            changed(x->streams[i].id, kAudioStreamPropertyPhysicalFormat, kAudioObjectPropertyScopeGlobal);
        }
    }
    return noErr;
}

static OSStatus
set_volume(Device *d, float volume)
{
    if (!isfinite(volume))
        return kAudioHardwareIllegalOperationError;
    volume = volume < 0 ? 0 : volume > 1 ? 1 : volume;
    if (volume == d->volume)
        return noErr;
    d->volume = volume;
    apply_gain(d);
    save_device(d);
    changed(d->id, kAudioDevicePropertyVolumeScalar, kAudioObjectPropertyScopeOutput);
    changed(d->id, kAudioDevicePropertyVolumeDecibels, kAudioObjectPropertyScopeOutput);
    changed(d->volumeID, kAudioLevelControlPropertyScalarValue, kAudioObjectPropertyScopeGlobal);
    changed(d->volumeID, kAudioLevelControlPropertyDecibelValue, kAudioObjectPropertyScopeGlobal);
    return noErr;
}

static OSStatus
set_mute(Device *d, bool mute)
{
    if (mute == d->mute)
        return noErr;
    d->mute = mute;
    apply_gain(d);
    save_device(d);
    changed(d->id, kAudioDevicePropertyMute, kAudioObjectPropertyScopeOutput);
    changed(d->muteID, kAudioBooleanControlPropertyValue, kAudioObjectPropertyScopeGlobal);
    return noErr;
}

static OSStatus
set_composition(Device *a, CFStringRef key, CFTypeRef value, CFTypeID type)
{
    if (!value || CFGetTypeID(value) != type)
        return kAudioHardwareIllegalOperationError;
    if (!key) { /* (all of it; what it is called stays) */
        CFMutableDictionaryRef next = CFDictionaryCreateMutableCopy(NULL, 0, value);
        CFStringRef uid = string(a->uid);
        CFDictionarySetValue(next, CFSTR(kAudioAggregateDeviceUIDKey), uid);
        CFRelease(uid);
        CFRelease(a->composition);
        a->composition = next;
    } else {
        CFDictionarySetValue((CFMutableDictionaryRef)a->composition, key, value);
    }
    if (resolve(a))
        parts_changed(a);
    device_changed(a, kAudioAggregateDevicePropertyComposition, kAudioObjectPropertyScopeGlobal);
    return noErr;
}

static OSStatus
set(Client *client, const Object *o, const AudioObjectPropertyAddress *a, const uint8_t *data, uint32_t size)
{
    uint32_t u = 0;
    float f = 0;
    double r = 0;
    AudioStreamBasicDescription format = {0};
    CFTypeRef plist = NULL;
    OSStatus e = kAudioHardwareUnsupportedOperationError;
    Device *d = o->device;
#define TAKE(x) do { if (size != sizeof x) return kAudioHardwareBadPropertySizeError; memcpy(&x, data, sizeof x); } while (0)
    if (o->kind == SystemObject) {
        TAKE(u);
        Object to = find(u, NULL); /* (never a private one) */
        for (int i = 0; i < 3; i++) {
            if (default_selectors[i] != a->mSelector)
                continue;
            if (to.kind != DeviceObject || !(i == 1 ? to.device->ins : to.device->outs))
                return kAudioHardwareBadDeviceError;
            CFStringRef key = string(default_keys[i]), uid = string(to.device->uid);
            CFDictionarySetValue(state, key, uid);
            CFRelease(key);
            CFRelease(uid);
            save_state();
            choose_defaults();
            return noErr;
        }
        return e;
    }
    switch (a->mSelector) {
    case kAudioDevicePropertyNominalSampleRate:
        TAKE(r);
        return set_rate(d, r);
    case kAudioStreamPropertyVirtualFormat:
    case kAudioStreamPropertyPhysicalFormat: {
        TAKE(format);
        AudioStreamBasicDescription want = float_format(format.mSampleRate, o->stream->channels);
        if (format.mFormatID != want.mFormatID || format.mFormatFlags != want.mFormatFlags ||
            format.mChannelsPerFrame != want.mChannelsPerFrame || format.mBitsPerChannel != 32)
            return kAudioDeviceUnsupportedFormatError;
        return set_rate(d, format.mSampleRate);
    }
    case kAudioDevicePropertyVolumeScalar:
    case kAudioLevelControlPropertyScalarValue:
        TAKE(f);
        return set_volume(d, f);
    case kAudioDevicePropertyVolumeDecibels:
    case kAudioLevelControlPropertyDecibelValue:
        TAKE(f);
        return set_volume(d, scalar_of(f));
    case kAudioDevicePropertyMute:
    case kAudioBooleanControlPropertyValue:
        TAKE(u);
        return set_mute(d, u != 0);
    case kAudioDevicePropertyHogMode:
        /* Taken by whoever asks while it's free, given back by asking again (or -1). */
        TAKE(u);
        if (d->hog != -1 && d->hog != client->pid)
            return kAudioDevicePermissionsError;
        os_unfair_lock_lock(&io_lock);
        d->hog = d->hog == client->pid || u == (uint32_t)-1 ? -1 : client->pid;
        os_unfair_lock_unlock(&io_lock);
        device_changed(d, kAudioDevicePropertyHogMode, kAudioObjectPropertyScopeGlobal);
        return noErr;
    }
    CFDataRef bytes = CFDataCreate(NULL, data, size);
    plist = CFPropertyListCreateWithData(NULL, bytes, 0, NULL, NULL);
    CFRelease(bytes);
    if (o->kind == DeviceObject && !d->driver) {
        CFTypeID dictionary = CFDictionaryGetTypeID(), array = CFArrayGetTypeID(), str = CFStringGetTypeID();
        switch (a->mSelector) {
        case kAudioAggregateDevicePropertyComposition: e = set_composition(d, NULL, plist, dictionary); break;
        case kAudioAggregateDevicePropertyMainSubDevice:
            e = set_composition(d, CFSTR(kAudioAggregateDeviceMainSubDeviceKey), plist, str);
            break;
        case kAudioAggregateDevicePropertyFullSubDeviceList:
            e = set_composition(d, CFSTR(kAudioAggregateDeviceSubDeviceListKey), plist, array);
            break;
        case kAudioAggregateDevicePropertyTapList:
            e = set_composition(d, CFSTR(kAudioAggregateDeviceTapListKey), plist, array);
            break;
        }
    } else if (o->kind == TapObject && plist && CFGetTypeID(plist) == CFDictionaryGetTypeID()) {
        Tap *t = o->tap, next = *t;
        if (t->client != client || !describe_tap(&next, plist, client) || next.channels != t->channels) {
            e = kAudioHardwareIllegalOperationError;
        } else {
            CFRelease(t->description);
            next.description = CFRetain(plist);
            strlcpy(next.uid, t->uid, sizeof next.uid);
            os_unfair_lock_lock(&io_lock);
            *t = next;
            os_unfair_lock_unlock(&io_lock);
            changed(t->id, kAudioTapPropertyDescription, kAudioObjectPropertyScopeGlobal);
            e = noErr;
        }
    }
    if (plist)
        CFRelease(plist);
    return e;
#undef TAKE
}

/* --- programs --- */

static void
client_gone(Client *client)
{
    for (Context *c = contexts; c; c = c->next)
        if (c->client == client) {
            stop_context(c, false);
            c->client = NULL;
        }
    for (Device *d = devices, *next; d; d = next) {
        next = d->next;
        if (d->client == client && !d->driver)
            destroy_aggregate(d);
        else if (d->hog == client->pid) {
            os_unfair_lock_lock(&io_lock);
            d->hog = -1;
            os_unfair_lock_unlock(&io_lock);
            device_changed(d, kAudioDevicePropertyHogMode, kAudioObjectPropertyScopeGlobal);
        }
    }
    for (Tap *t = taps, *next; t; t = next) {
        next = t->next;
        if (t->client == client)
            destroy_tap(t);
    }
    for (Client **p = &clients; *p; p = &(*p)->next)
        if (*p == client) {
            *p = client->next;
            break;
        }
    mach_port_mod_refs(mach_task_self(), client->port, MACH_PORT_RIGHT_RECEIVE, -1);
    if (MACH_PORT_VALID(client->notify))
        mach_port_deallocate(mach_task_self(), client->notify);
    process_changed(kAudioObjectSystemObject, kAudioHardwarePropertyProcessObjectList);
    free(client);
    collect();
}

static OSStatus
connect_client(FinchAudioRequest *q, const audit_token_t *token, FinchAudioReply *reply)
{
    Client *c = calloc(1, sizeof *c);
    c->pid = audit_token_to_pid(*token);
    c->token = *token;
    c->notify = q->port.name;
    q->port.name = MACH_PORT_NULL; /* (taken) */
    if (q->dataSize < sizeof c->bundle)
        memcpy(c->bundle, q->bytes, q->dataSize);
    mach_port_t old = MACH_PORT_NULL;
    if (mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &c->port)) {
        free(c);
        return kAudioHardwareUnspecifiedError;
    }
    mach_port_insert_right(mach_task_self(), c->port, c->port, MACH_MSG_TYPE_MAKE_SEND);
    mach_port_request_notification(mach_task_self(), c->port, MACH_NOTIFY_NO_SENDERS, 1, c->port,
                                   MACH_MSG_TYPE_MAKE_SEND_ONCE, &old);
    mach_port_move_member(mach_task_self(), c->port, port_set);
    c->id = next_id++;
    c->next = clients;
    clients = c;
    reply->port.name = c->port;
    reply->port.disposition = MACH_MSG_TYPE_MOVE_SEND;
    reply->value = c->id;
    process_changed(kAudioObjectSystemObject, kAudioHardwarePropertyProcessObjectList);
    return noErr;
}

static OSStatus
create_from(Client *client, FinchAudioRequest *q, uint64_t *id)
{
    CFDataRef data = CFDataCreate(NULL, q->bytes, q->dataSize);
    CFTypeRef d = CFPropertyListCreateWithData(NULL, data, 0, NULL, NULL);
    CFRelease(data);
    OSStatus e = kAudioHardwareIllegalOperationError;
    if (d && CFGetTypeID(d) == CFDictionaryGetTypeID())
        e = q->op == FinchAudioCreateTap ? create_tap(client, d, id) : create_aggregate(client, d, id);
    if (d)
        CFRelease(d);
    return e;
}

static OSStatus
serve(Client *client, FinchAudioRequest *q, FinchAudioReply *reply)
{
    if (q->qualifierSize > sizeof q->bytes || q->dataSize > sizeof q->bytes - q->qualifierSize ||
        q->header.msgh_size < offsetof(FinchAudioRequest, bytes) + q->qualifierSize + q->dataSize)
        return kAudioHardwareBadPropertySizeError;
    Object o = find(q->object, client);
    AudioObjectPropertyAddress a = {q->selector, q->scope, q->element};
    switch (q->op) {
    case FinchAudioProperty: {
        if (o.kind == NoObject)
            return kAudioHardwareBadObjectError;
        Value v = {.capacity = sizeof reply->bytes, .bytes = reply->bytes};
        OSStatus e = get(client, &o, &a, (const char *)q->bytes, q->qualifierSize, &v);
        reply->kind = v.kind;
        reply->settable = v.settable;
        reply->value = v.size;
        if (e || q->mode == FinchAudioInfo)
            return e;
        if (q->mode == FinchAudioSet)
            return v.settable ? set(client, &o, &a, q->bytes + q->qualifierSize, q->dataSize)
                              : kAudioHardwareUnsupportedOperationError;
        reply->size = v.size;
        return noErr;
    }
    case FinchAudioCreateAggregate:
    case FinchAudioCreateTap:
        return create_from(client, q, &reply->value);
    case FinchAudioDestroyAggregate:
        if (o.kind != DeviceObject || o.device->driver)
            return kAudioHardwareBadObjectError;
        destroy_aggregate(o.device);
        return noErr;
    case FinchAudioDestroyTap:
        if (o.kind != TapObject || o.tap->client != client)
            return kAudioHardwareBadObjectError;
        destroy_tap(o.tap);
        return noErr;
    case FinchAudioOpenIO:
    case FinchAudioStartIO:
    case FinchAudioStopIO:
    case FinchAudioCloseIO: {
        if (o.kind != DeviceObject)
            return kAudioHardwareBadDeviceError;
        if (q->op == FinchAudioOpenIO)
            return open_io(client, o.device, reply);
        if (q->op == FinchAudioStartIO)
            return start_io(client, o.device, q->selector);
        Context *c = context_of(client, o.device);
        if (!c)
            return noErr;
        stop_context(c, false);
        if (q->op == FinchAudioCloseIO)
            c->client = NULL;
        collect();
        return noErr;
    }
    case FinchAudioListen:
        client->processes = true;
        return noErr;
    case FinchAudioTest: {
        if (!service_name)
            return kAudioHardwareIllegalOperationError;
        if (q->selector > 1) {
            test_capture = q->selector == 3;
            return noErr;
        }
        Device *extra = find_device("org.finch.audio.extra", NULL);
        if (q->selector && !extra)
            audio_device_add(null_driver("org.finch.audio.extra", "Extra", NULL));
        else if (!q->selector && extra)
            audio_device_remove(extra);
        return noErr;
    }
    default:
        return kAudioHardwareUnsupportedOperationError;
    }
}

static void
answer(FinchAudioRequest *q, FinchAudioReply *r)
{
    if (!MACH_PORT_VALID(q->header.msgh_remote_port))
        return;
    r->header.msgh_bits = MACH_MSGH_BITS_SET(MACH_MSGH_BITS_REMOTE(q->header.msgh_bits), 0, 0, MACH_MSGH_BITS_COMPLEX);
    r->header.msgh_remote_port = q->header.msgh_remote_port;
    r->header.msgh_id = FINCH_AUDIO_MESSAGE + 1;
    r->header.msgh_size = (mach_msg_size_t)(offsetof(FinchAudioReply, bytes) + ((r->size + 3) & ~3u));
    r->body.msgh_descriptor_count = 1;
    r->port.type = MACH_MSG_PORT_DESCRIPTOR;
    if (!r->port.disposition)
        r->port.disposition = MACH_MSG_TYPE_COPY_SEND;
    if (mach_msg(&r->header, MACH_SEND_MSG | MACH_SEND_TIMEOUT, r->header.msgh_size, 0, MACH_PORT_NULL, 0, MACH_PORT_NULL))
        mach_msg_destroy(&r->header);
    q->header.msgh_remote_port = MACH_PORT_NULL; /* (the reply took it) */
}

static mach_port_t
new_port(void)
{
    mach_port_t p = MACH_PORT_NULL;
    mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &p);
    return p;
}

/* Root is only needed to make the settings' folder. */
static void
drop_privileges(void)
{
    if (geteuid())
        return;
    struct passwd *pw = getpwnam("_coreaudiod");
    if (!pw)
        pw = getpwnam("nobody");
    if (!pw) {
        fprintf(stderr, "finch-audiod: no account to run as\n");
        exit(1);
    }
    char folder[1024];
    strlcpy(folder, state_path, sizeof folder);
    char *slash = strrchr(folder, '/');
    if (slash && slash != folder) {
        *slash = 0;
        mkdir(folder, 0755);
        chown(folder, pw->pw_uid, pw->pw_gid);
    }
    if (setgid(pw->pw_gid) || initgroups(pw->pw_name, (int)pw->pw_gid) || setuid(pw->pw_uid)) {
        fprintf(stderr, "finch-audiod: can't change account: %s\n", strerror(errno));
        exit(1);
    }
}

int
main(int argc, char **argv)
{
    const char *record = NULL;
    bool chosen = false;
    for (int i = 1; i + 1 < argc; i += 2) {
        if (!strcmp(argv[i], "--service"))
            service_name = argv[i + 1];
        else if (!strcmp(argv[i], "--record"))
            record = argv[i + 1];
        else if (!strcmp(argv[i], "--state"))
            state_path = argv[i + 1], chosen = true;
    }
    if (service_name && !chosen)
        state_path = "/dev/null/none"; /* (a private server keeps nothing it wasn't told to) */
    mach_port_t service = MACH_PORT_NULL;
    kern_return_t kr;
    if (service_name) {
        service = new_port();
        mach_port_insert_right(mach_task_self(), service, service, MACH_MSG_TYPE_MAKE_SEND);
        kr = bootstrap_register(bootstrap_port, (char *)service_name, service);
    } else {
        kr = bootstrap_check_in(bootstrap_port, FINCH_AUDIO_SERVICE, &service);
        drop_privileges();
    }
    if (kr) {
        fprintf(stderr, "finch-audiod: no service port (%d)\n", kr);
        return 1;
    }
    mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_PORT_SET, &port_set);
    internal_port = new_port();
    mach_port_move_member(mach_task_self(), service, port_set);
    mach_port_move_member(mach_task_self(), internal_port, port_set);
    load_state();
    audio_device_add(null_driver("org.finch.audio.null", "No Sound Output (no audio hardware)", record));

    static union {
        FinchAudioRequest q;
        uint8_t room[sizeof(FinchAudioRequest) + sizeof(mach_msg_max_trailer_t)];
    } in;
    static FinchAudioReply reply;
    for (;;) {
        memset(&in.q, 0, offsetof(FinchAudioRequest, bytes) + 256);
        kr = mach_msg(&in.q.header,
                      MACH_RCV_MSG | MACH_RCV_TRAILER_TYPE(MACH_MSG_TRAILER_FORMAT_0) |
                          MACH_RCV_TRAILER_ELEMENTS(MACH_RCV_TRAILER_AUDIT),
                      0, sizeof in, port_set, MACH_MSG_TIMEOUT_NONE, MACH_PORT_NULL);
        if (kr) {
            if (kr == MACH_RCV_TOO_LARGE || kr == MACH_RCV_INTERRUPTED)
                continue;
            fprintf(stderr, "finch-audiod: receive: 0x%x\n", kr);
            return 1;
        }
        mach_port_t to = in.q.header.msgh_local_port;
        if (to == internal_port) {
            collect();
            continue;
        }
        Client *client = clients;
        while (client && client->port != to)
            client = client->next;
        if (client && in.q.header.msgh_id == MACH_NOTIFY_NO_SENDERS) {
            client_gone(client);
            continue;
        }
        bool formed = in.q.header.msgh_id == FINCH_AUDIO_MESSAGE && (in.q.header.msgh_bits & MACH_MSGH_BITS_COMPLEX) &&
                      in.q.header.msgh_size >= offsetof(FinchAudioRequest, bytes) && in.q.body.msgh_descriptor_count == 1 &&
                      in.q.port.type == MACH_MSG_PORT_DESCRIPTOR;
        if (formed) {
            memset(&reply, 0, offsetof(FinchAudioReply, bytes));
            const mach_msg_audit_trailer_t *trailer =
                (const void *)((const uint8_t *)&in + round_msg(in.q.header.msgh_size));
            if (client)
                reply.status = serve(client, &in.q, &reply);
            else if (to == service && in.q.op == FinchAudioConnect &&
                     in.q.dataSize <= in.q.header.msgh_size - offsetof(FinchAudioRequest, bytes))
                reply.status = connect_client(&in.q, &trailer->msgh_audit, &reply);
            else
                reply.status = kAudioHardwareIllegalOperationError;
            answer(&in.q, &reply);
        }
        mach_msg_destroy(&in.q.header);
    }
}
