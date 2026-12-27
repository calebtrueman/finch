/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * CoreAudio's object and property API (AudioHardware.h). The objects are finch-audiod's
 * (docs/design/AUDIO.md): most properties are asked of it, as HALConnection.c does; those that
 * belong to the program (its IO, in HALDevice.c, and some of the system object's) are kept here.
 * With no server the system object is the only one: it has no devices, its default devices are
 * kAudioObjectUnknown, and other objects are bad objects, as on a Mac with no audio devices.
 */
#include "HALInternal.h"
#include <Block.h>
#include <CoreAudio/AudioHardwareDeprecated.h>
#include <CoreAudio/AudioHardwareTapping.h>
#include <CoreAudio/HostTime.h>
#include <dispatch/dispatch.h>
#include <mach/mach_time.h>
#include <math.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

_Atomic bool HALProcessSilent, HALProcessDeaf;

/* The system object's properties, their sizes (0: a variable list, empty) and whether
 * Apple's lets them be set: the set Apple's system object has (it has no name, maker or
 * base class). */
static UInt32
system_property_size(AudioObjectPropertySelector s, Boolean *known, Boolean *settable)
{
    *known = true;
    *settable = false;
    switch (s) {
    case kAudioHardwarePropertyDevices:
    case kAudioObjectPropertyOwnedObjects:
    case kAudioHardwarePropertyPlugInList:
    case kAudioHardwarePropertyBoxList:
    case kAudioHardwarePropertyClockDeviceList:
    case kAudioHardwarePropertyTransportManagerList:
    case kAudioHardwarePropertyProcessObjectList:
    case kAudioHardwarePropertyTapList:
        return 0;
    case kAudioHardwarePropertyDefaultInputDevice:
    case kAudioHardwarePropertyDefaultOutputDevice:
    case kAudioHardwarePropertyDefaultSystemOutputDevice:
        *settable = true;
        return sizeof(AudioObjectID);
    case kAudioObjectPropertyOwner:
    case kAudioHardwarePropertyTranslateUIDToDevice:
    case kAudioHardwarePropertyTranslateBundleIDToPlugIn:
    case kAudioHardwarePropertyTranslateBundleIDToTransportManager:
    case kAudioHardwarePropertyTranslateUIDToBox:
    case kAudioHardwarePropertyTranslateUIDToClockDevice:
    case kAudioHardwarePropertyTranslatePIDToProcessObject:
    case kAudioHardwarePropertyTranslateUIDToTap:
        return sizeof(AudioObjectID);
    case kAudioHardwarePropertyMixStereoToMono:
    case kAudioHardwarePropertySleepingIsAllowed:
    case kAudioHardwarePropertyUnloadingIsAllowed:
    case kAudioHardwarePropertyHogModeIsAllowed:
    case kAudioHardwarePropertyPowerHint:
    case kAudioHardwarePropertyUserIDChanged:
    case kAudioHardwarePropertyProcessInputMute:
    case kAudioHardwarePropertyProcessIsAudible:
        *settable = true;
        return sizeof(UInt32);
    case kAudioHardwarePropertyIsInitingOrExiting:
    case kAudioHardwarePropertyUserSessionIsActiveOrHeadless:
    case kAudioHardwarePropertyProcessIsMain:
        return sizeof(UInt32);
    case kAudioObjectPropertyClass:
        return sizeof(AudioClassID);
    case kAudioObjectPropertyCreator:
        return sizeof(CFStringRef);
    default:
        *known = false;
        return 0;
    }
}

/* The system object's properties that are the program's own: what it last set, or the default. */
static struct { AudioObjectPropertySelector selector; _Atomic UInt32 value; } own_values[] = {
    {kAudioHardwarePropertySleepingIsAllowed, 1}, {kAudioHardwarePropertyUnloadingIsAllowed, 1},
    {kAudioHardwarePropertyHogModeIsAllowed, 1},  {kAudioHardwarePropertyPowerHint, 0},
    {kAudioHardwarePropertyProcessInputMute, 0},  {kAudioHardwarePropertyProcessIsAudible, 1},
};

static _Atomic UInt32 *
own_value(AudioObjectPropertySelector s)
{
    for (size_t i = 0; i < sizeof own_values / sizeof *own_values; i++)
        if (own_values[i].selector == s)
            return &own_values[i].value;
    return NULL;
}

/* Whether the system object's answer comes from here even with a server. */
static bool
system_is_local(AudioObjectPropertySelector s)
{
    switch (s) {
    case kAudioHardwarePropertyMixStereoToMono:
    case kAudioHardwarePropertyUserIDChanged:
    case kAudioHardwarePropertyIsInitingOrExiting:
    case kAudioHardwarePropertyUserSessionIsActiveOrHeadless:
    case kAudioHardwarePropertyProcessIsMain:
    case kAudioObjectPropertyOwner:
    case kAudioObjectPropertyClass:
    case kAudioObjectPropertyCreator:
        return true;
    default:
        return own_value(s) != NULL;
    }
}

static OSStatus
local_system_data(AudioObjectPropertySelector s, UInt32 *ioDataSize, void *outData)
{
    Boolean known, settable;
    UInt32 size = system_property_size(s, &known, &settable);
    if (!known)
        return kAudioHardwareUnknownPropertyError;
    if (*ioDataSize < size || (size && !outData))
        return kAudioHardwareBadPropertySizeError;
    _Atomic UInt32 *value = own_value(s);
    if (value)
        *(UInt32 *)outData = atomic_load(value);
    else if (s == kAudioObjectPropertyClass)
        *(AudioClassID *)outData = kAudioSystemObjectClassID;
    else if (s == kAudioObjectPropertyCreator)
        *(CFStringRef *)outData = CFSTR("com.apple.audio.CoreAudio");
    else if (s == kAudioHardwarePropertyUserSessionIsActiveOrHeadless || s == kAudioHardwarePropertyProcessIsMain)
        *(UInt32 *)outData = 1;
    else if (size)
        memset(outData, 0, size);
    *ioDataSize = size;
    return kAudioHardwareNoError;
}

/* --- asking the server --- */

/* The qualifier as the server takes it: the text of a CFString, or the bytes. */
static OSStatus
qualifier_bytes(AudioObjectPropertySelector s, UInt32 size, const void *data, char *text, const void **bytes, UInt32 *count)
{
    *bytes = data;
    *count = data ? size : 0;
    switch (s) {
    case kAudioHardwarePropertyTranslateUIDToDevice:
    case kAudioHardwarePropertyTranslateBundleIDToPlugIn:
    case kAudioHardwarePropertyTranslateBundleIDToTransportManager:
    case kAudioHardwarePropertyTranslateUIDToBox:
    case kAudioHardwarePropertyTranslateUIDToClockDevice:
    case kAudioHardwarePropertyTranslateUIDToTap:
        break;
    default:
        return noErr;
    }
    CFStringRef string = data && size == sizeof string ? *(const CFStringRef *)data : NULL;
    if (!string)
        return kAudioHardwareBadPropertySizeError;
    if (!CFStringGetCString(string, text, 256, kCFStringEncodingUTF8))
        text[0] = 0;
    *bytes = text;
    *count = (UInt32)strlen(text);
    return noErr;
}

/* The size of one element of a property that is a list; 0 for the others. */
static UInt32
element_size(AudioObjectPropertySelector s)
{
    switch (s) {
    case kAudioHardwarePropertyDevices:
    case kAudioHardwarePropertyPlugInList:
    case kAudioHardwarePropertyBoxList:
    case kAudioHardwarePropertyClockDeviceList:
    case kAudioHardwarePropertyTransportManagerList:
    case kAudioHardwarePropertyProcessObjectList:
    case kAudioHardwarePropertyTapList:
    case kAudioObjectPropertyOwnedObjects:
    case kAudioObjectPropertyControlList:
    case kAudioDevicePropertyRelatedDevices:
    case kAudioDevicePropertyStreams:
    case kAudioProcessPropertyDevices:
    case kAudioAggregateDevicePropertyActiveSubDeviceList:
    case kAudioAggregateDevicePropertySubTapList:
        return sizeof(AudioObjectID);
    case kAudioDevicePropertyAvailableNominalSampleRates:
        return sizeof(AudioValueRange);
    case kAudioStreamPropertyAvailableVirtualFormats:
    case kAudioStreamPropertyAvailablePhysicalFormats:
        return sizeof(AudioStreamRangedDescription);
    default:
        return 0;
    }
}

/* Volume in decibels and as a scalar: the taper of finch-audiod (db_of and scalar_of there). */
static bool
convert_volume(AudioObjectPropertySelector s, const AudioValueRange *range, Float32 *v)
{
    Float32 low = (Float32)range->mMinimum, span = (Float32)(range->mMaximum - range->mMinimum);
    if (s == kAudioDevicePropertyVolumeScalarToDecibels || s == kAudioLevelControlPropertyConvertScalarToDecibels) {
        Float32 scalar = *v < 0 ? 0 : *v > 1 ? 1 : *v;
        *v = low + span * sqrtf(scalar);
        return true;
    }
    if (s == kAudioDevicePropertyVolumeDecibelsToScalar || s == kAudioLevelControlPropertyConvertDecibelsToScalar) {
        Float32 part = span > 0 ? (*v - low) / span : 0;
        part = part < 0 ? 0 : part > 1 ? 1 : part;
        *v = part * part;
        return true;
    }
    return false;
}

static OSStatus
ask(AudioObjectID object, const AudioObjectPropertyAddress *a, uint32_t mode, UInt32 qualifierSize, const void *qualifier,
    FinchAudioReply *r)
{
    char text[256];
    const void *bytes;
    UInt32 count;
    OSStatus e = mode == FinchAudioInfo ? noErr : qualifier_bytes(a->mSelector, qualifierSize, qualifier, text, &bytes, &count);
    if (e)
        return e;
    if (mode == FinchAudioInfo)
        bytes = NULL, count = 0;
    if (a->mSelector == kAudioHardwarePropertyTranslatePIDToProcessObject && !count) { /* (just what it's like) */
        static const pid_t none = -1;
        if (mode != FinchAudioInfo)
            return kAudioHardwareBadPropertySizeError;
        bytes = &none, count = sizeof none;
    }
    e = HALRequest(FinchAudioProperty, mode, object, a, bytes, count, NULL, 0, r);
    return e == HALNoServer && object != kAudioObjectSystemObject ? kAudioHardwareBadObjectError : e;
}

bool
HALIsDevice(AudioObjectID device)
{
    FinchAudioReply r;
    AudioObjectPropertyAddress a = {kAudioObjectPropertyClass, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    if (device == kAudioObjectSystemObject || ask(device, &a, FinchAudioGet, 0, NULL, &r) || r.size != 4)
        return false;
    AudioClassID class;
    memcpy(&class, r.bytes, 4);
    return class == kAudioDeviceClassID || class == kAudioAggregateDeviceClassID;
}

/* --- the API --- */

/* What a property is like: its size and whether it can be set. */
static OSStatus
info(AudioObjectID object, const AudioObjectPropertyAddress *a, UInt32 qualifierSize, const void *qualifier, UInt32 *size,
     Boolean *settable)
{
    bool known;
    Boolean systemKnown;
    FinchAudioReply r;
    if (object == kAudioObjectSystemObject) {
        *size = system_property_size(a->mSelector, &systemKnown, settable);
        if (system_is_local(a->mSelector)) {
            if (!own_value(a->mSelector))
                *settable = a->mSelector == kAudioHardwarePropertyMixStereoToMono ||
                            a->mSelector == kAudioHardwarePropertyUserIDChanged;
            return noErr;
        }
        if (!systemKnown)
            return kAudioHardwareUnknownPropertyError;
        OSStatus e = ask(object, a, FinchAudioInfo, 0, NULL, &r);
        if (e == HALNoServer)
            return noErr;
        if (!e)
            *size = (UInt32)r.value;
        return e;
    }
    OSStatus e = HALDeviceProperty(object, a, false, size, NULL, &known, settable);
    if (known)
        return e;
    e = ask(object, a, FinchAudioInfo, qualifierSize, qualifier, &r);
    if (e)
        return e;
    *size = r.kind == FinchAudioRaw ? (UInt32)r.value : (UInt32)sizeof(CFTypeRef);
    *settable = r.settable != 0;
    return noErr;
}

Boolean
AudioObjectHasProperty(AudioObjectID inObjectID, const AudioObjectPropertyAddress *inAddress)
{
    UInt32 size;
    Boolean settable;
    return inAddress && !info(inObjectID, inAddress, 0, NULL, &size, &settable);
}

OSStatus
AudioObjectIsPropertySettable(AudioObjectID inObjectID, const AudioObjectPropertyAddress *inAddress, Boolean *outIsSettable)
{
    UInt32 size;
    Boolean settable = false;
    if (!inAddress)
        return inObjectID == kAudioObjectSystemObject ? kAudioHardwareUnknownPropertyError : kAudioHardwareBadObjectError;
    OSStatus e = info(inObjectID, inAddress, 0, NULL, &size, &settable);
    if (!e && outIsSettable)
        *outIsSettable = settable;
    return e;
}

OSStatus
AudioObjectGetPropertyDataSize(AudioObjectID inObjectID, const AudioObjectPropertyAddress *inAddress,
                               UInt32 inQualifierDataSize, const void *inQualifierData, UInt32 *outDataSize)
{
    Boolean settable;
    UInt32 size = 0;
    if (!inAddress || !outDataSize)
        return kAudioHardwareIllegalOperationError;
    OSStatus e = info(inObjectID, inAddress, inQualifierDataSize, inQualifierData, &size, &settable);
    if (!e)
        *outDataSize = size;
    return e;
}

static OSStatus
get_converted(AudioObjectID object, const AudioObjectPropertyAddress *a, UInt32 *ioDataSize, void *outData)
{
    FinchAudioReply r;
    AudioObjectPropertyAddress ranges = *a;
    AudioValueRange range;
    bool control = a->mSelector == kAudioLevelControlPropertyConvertScalarToDecibels ||
                   a->mSelector == kAudioLevelControlPropertyConvertDecibelsToScalar;
    ranges.mSelector = control ? kAudioLevelControlPropertyDecibelRange : kAudioDevicePropertyVolumeRangeDecibels;
    OSStatus e = ask(object, &ranges, FinchAudioGet, 0, NULL, &r);
    if (e)
        return e;
    if (r.size != sizeof range || *ioDataSize < sizeof(Float32) || !outData)
        return kAudioHardwareBadPropertySizeError;
    memcpy(&range, r.bytes, sizeof range);
    convert_volume(a->mSelector, &range, outData);
    *ioDataSize = sizeof(Float32);
    return noErr;
}

OSStatus
AudioObjectGetPropertyData(AudioObjectID inObjectID, const AudioObjectPropertyAddress *inAddress, UInt32 inQualifierDataSize,
                           const void *inQualifierData, UInt32 *ioDataSize, void *outData)
{
    bool known;
    Boolean settable;
    FinchAudioReply r;
    if (!inAddress || !ioDataSize)
        return kAudioHardwareIllegalOperationError;
    AudioObjectPropertySelector s = inAddress->mSelector;
    if (inObjectID == kAudioObjectSystemObject && system_is_local(s))
        return local_system_data(s, ioDataSize, outData);
    if (inObjectID != kAudioObjectSystemObject) {
        if (!outData)
            return kAudioHardwareIllegalOperationError;
        OSStatus e = HALDeviceProperty(inObjectID, inAddress, false, ioDataSize, outData, &known, &settable);
        if (known)
            return e;
        switch (s) {
        case kAudioDevicePropertyVolumeScalarToDecibels:
        case kAudioDevicePropertyVolumeDecibelsToScalar:
        case kAudioLevelControlPropertyConvertScalarToDecibels:
        case kAudioLevelControlPropertyConvertDecibelsToScalar:
            return get_converted(inObjectID, inAddress, ioDataSize, outData);
        }
    }
    OSStatus e = ask(inObjectID, inAddress, FinchAudioGet, inQualifierDataSize, inQualifierData, &r);
    if (e == HALNoServer)
        return local_system_data(s, ioDataSize, outData);
    if (e)
        return e;
    if (r.kind == FinchAudioRaw) {
        UInt32 size = r.size, each = element_size(s);
        if (*ioDataSize < size) { /* (as much of a list as there's room for) */
            if (!each)
                return kAudioHardwareBadPropertySizeError;
            size = *ioDataSize / each * each;
        }
        if (size && !outData)
            return kAudioHardwareBadPropertySizeError;
        if (size)
            memcpy(outData, r.bytes, size);
        *ioDataSize = size;
        return noErr;
    }
    if (*ioDataSize < sizeof(CFTypeRef) || !outData)
        return kAudioHardwareBadPropertySizeError;
    CFTypeRef value = NULL;
    if (r.kind == FinchAudioString) {
        value = CFStringCreateWithBytes(NULL, r.bytes, r.size, kCFStringEncodingUTF8, false);
    } else {
        CFDataRef data = CFDataCreateWithBytesNoCopy(NULL, r.bytes, r.size, kCFAllocatorNull);
        value = CFPropertyListCreateWithData(NULL, data, kCFPropertyListImmutable, NULL, NULL);
        CFRelease(data);
        if (value && s == kAudioTapPropertyDescription) {
            void *description = HALCreateTapDescription(value);
            CFRelease(value);
            value = description;
        }
    }
    if (!value)
        return kAudioHardwareUnspecifiedError;
    *(CFTypeRef *)outData = value;
    *ioDataSize = sizeof(CFTypeRef);
    return noErr;
}

OSStatus
AudioObjectSetPropertyData(AudioObjectID inObjectID, const AudioObjectPropertyAddress *inAddress, UInt32 inQualifierDataSize,
                           const void *inQualifierData, UInt32 inDataSize, const void *inData)
{
    bool known;
    Boolean settable;
    if (!inAddress)
        return kAudioHardwareIllegalOperationError;
    AudioObjectPropertySelector s = inAddress->mSelector;
    if (inObjectID == kAudioObjectSystemObject) {
        _Atomic UInt32 *value = own_value(s);
        if (value) {
            if (inDataSize != sizeof(UInt32) || !inData)
                return kAudioHardwareBadPropertySizeError;
            UInt32 v = *(const UInt32 *)inData;
            if (atomic_exchange(value, v) != v) {
                if (s == kAudioHardwarePropertyProcessIsAudible)
                    atomic_store(&HALProcessSilent, !v);
                else if (s == kAudioHardwarePropertyProcessInputMute)
                    atomic_store(&HALProcessDeaf, v != 0);
                AudioObjectPropertyAddress a = {s, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
                dispatch_async(HALNotificationQueue(), ^{
                    HALNotify(kAudioObjectSystemObject, &a);
                });
            }
            return noErr;
        }
        Boolean there;
        system_property_size(s, &there, &settable);
        if (!there)
            return kAudioHardwareUnknownPropertyError;
        if (system_is_local(s))
            return kAudioHardwareIllegalOperationError;
    } else {
        if (!inData)
            return HALIsDevice(inObjectID) ? kAudioHardwareIllegalOperationError : kAudioHardwareBadObjectError;
        UInt32 size = inDataSize;
        OSStatus e = HALDeviceProperty(inObjectID, inAddress, true, &size, (void *)(uintptr_t)inData, &known, &settable);
        if (known)
            return e;
    }
    CFTypeRef plist = NULL;
    CFDataRef data = NULL;
    switch (s) {
    case kAudioAggregateDevicePropertyComposition:
    case kAudioAggregateDevicePropertyMainSubDevice:
    case kAudioAggregateDevicePropertyFullSubDeviceList:
    case kAudioAggregateDevicePropertyTapList:
    case kAudioTapPropertyDescription:
        if (inDataSize != sizeof plist || !inData || !(plist = *(const CFTypeRef *)inData))
            return kAudioHardwareBadPropertySizeError;
        plist = s == kAudioTapPropertyDescription ? HALCopyTapPlist((void *)(uintptr_t)plist) : CFRetain(plist);
        data = HALCopyPlistData(plist);
        CFRelease(plist);
        if (!data)
            return kAudioHardwareIllegalOperationError;
    }
    OSStatus e = HALRequest(FinchAudioProperty, FinchAudioSet, inObjectID, inAddress, NULL, 0, data ? CFDataGetBytePtr(data) : inData,
                            data ? (uint32_t)CFDataGetLength(data) : inDataSize, NULL);
    if (data)
        CFRelease(data);
    if (e == HALNoServer)
        return inObjectID == kAudioObjectSystemObject ? kAudioHardwareIllegalOperationError : kAudioHardwareBadObjectError;
    return e;
}

/* --- listeners --- */

typedef struct Listener {
    struct Listener *next;
    AudioObjectID object;
    AudioObjectPropertyAddress address;
    AudioObjectPropertyListenerProc proc;
    void *data;
    AudioObjectPropertyListenerBlock block, given;
    dispatch_queue_t queue;
    /* the older calls' */
    void *old;
    enum { NotOld, OldHardware, OldDevice, OldStream } kind;
} Listener;
static pthread_mutex_t listeners_lock = PTHREAD_MUTEX_INITIALIZER;
static Listener *listeners;

static bool
matches(const AudioObjectPropertyAddress *wanted, const AudioObjectPropertyAddress *is)
{
    return (wanted->mSelector == is->mSelector || wanted->mSelector == kAudioObjectPropertySelectorWildcard) &&
           (wanted->mScope == is->mScope || wanted->mScope == kAudioObjectPropertyScopeWildcard) &&
           (wanted->mElement == is->mElement || wanted->mElement == kAudioObjectPropertyElementWildcard);
}

void
HALNotify(AudioObjectID object, const AudioObjectPropertyAddress *address)
{
    size_t count = 0;
    pthread_mutex_lock(&listeners_lock);
    for (Listener *l = listeners; l; l = l->next)
        count += l->object == object && matches(&l->address, address);
    Listener *found = count ? calloc(count, sizeof *found) : NULL;
    count = 0;
    for (Listener *l = listeners; found && l; l = l->next)
        if (l->object == object && matches(&l->address, address)) {
            found[count] = *l;
            if (l->block)
                found[count].block = Block_copy(l->block), found[count].queue ? dispatch_retain(l->queue) : (void)0;
            count++;
        }
    pthread_mutex_unlock(&listeners_lock);
    for (size_t i = 0; i < count; i++) {
        Listener *l = &found[i];
        const AudioObjectPropertyAddress a = *address;
        Boolean input = a.mScope == kAudioObjectPropertyScopeInput;
        if (l->block) {
            AudioObjectPropertyListenerBlock block = l->block;
            void (^run)(void) = ^{
                block(1, &a);
                Block_release(block);
            };
            if (l->queue) {
                dispatch_async(l->queue, run);
                dispatch_release(l->queue);
            } else {
                run();
            }
        } else if (l->kind == OldHardware) {
            ((AudioHardwarePropertyListenerProc)l->old)(a.mSelector, l->data);
        } else if (l->kind == OldDevice) {
            ((AudioDevicePropertyListenerProc)l->old)(object, a.mElement, input, a.mSelector, l->data);
        } else if (l->kind == OldStream) {
            ((AudioStreamPropertyListenerProc)l->old)(object, a.mElement, a.mSelector, l->data);
        } else {
            l->proc(object, 1, &a, l->data);
        }
    }
    free(found);
}

/* News from the server (on the notification queue): our own IO first, then the listeners. */
void
HALPropertyChanged(AudioObjectID object, const AudioObjectPropertyAddress *address)
{
    if (object != kAudioObjectSystemObject)
        HALDeviceChanged(object, address->mSelector);
    HALNotify(object, address);
}

static OSStatus
listen(const Listener *like)
{
    Boolean known, settable;
    AudioObjectPropertySelector s = like->address.mSelector;
    if (like->object != kAudioObjectSystemObject) {
        FinchAudioReply r;
        AudioObjectPropertyAddress a = {kAudioObjectPropertyClass, kAudioObjectPropertyScopeGlobal, 0};
        if (ask(like->object, &a, FinchAudioGet, 0, NULL, &r))
            return kAudioHardwareBadObjectError;
        AudioClassID class;
        memcpy(&class, r.bytes, 4);
        if (class == kAudioProcessClassID)
            HALRequest(FinchAudioListen, 0, 0, NULL, NULL, 0, NULL, 0, NULL);
    } else if (s == kAudioHardwarePropertyProcessObjectList || s == kAudioObjectPropertySelectorWildcard) {
        HALRequest(FinchAudioListen, 0, 0, NULL, NULL, 0, NULL, 0, NULL);
    } else {
        /* (connects, so that there's news to come) */
        system_property_size(s, &known, &settable);
        if (known)
            HALRequest(FinchAudioProperty, FinchAudioInfo, kAudioObjectSystemObject, &like->address, NULL, 0, NULL, 0, NULL);
    }
    Listener *l = calloc(1, sizeof *l);
    *l = *like;
    pthread_mutex_lock(&listeners_lock);
    l->next = listeners;
    listeners = l;
    pthread_mutex_unlock(&listeners_lock);
    return noErr;
}

static OSStatus
unlisten(const Listener *like)
{
    Listener *found = NULL;
    pthread_mutex_lock(&listeners_lock);
    for (Listener **p = &listeners; *p; p = &(*p)->next) {
        Listener *l = *p;
        if (l->object == like->object && !memcmp(&l->address, &like->address, sizeof l->address) && l->proc == like->proc &&
            l->old == like->old && l->given == like->given && (like->old || l->data == like->data) && l->queue == like->queue) {
            *p = l->next;
            found = l;
            break;
        }
    }
    pthread_mutex_unlock(&listeners_lock);
    if (found) {
        if (found->block)
            Block_release(found->block);
        if (found->queue)
            dispatch_release(found->queue);
        free(found);
    } else if (like->object != kAudioObjectSystemObject && !like->old) {
        FinchAudioReply r;
        AudioObjectPropertyAddress a = {kAudioObjectPropertyClass, kAudioObjectPropertyScopeGlobal, 0};
        return ask(like->object, &a, FinchAudioInfo, 0, NULL, &r) ? kAudioHardwareBadObjectError : noErr;
    }
    return noErr;
}

OSStatus
AudioObjectAddPropertyListener(AudioObjectID inObjectID, const AudioObjectPropertyAddress *inAddress,
                               AudioObjectPropertyListenerProc inListener, void *inClientData)
{
    if (!inAddress || !inListener)
        return kAudioHardwareIllegalOperationError;
    return listen(&(Listener){.object = inObjectID, .address = *inAddress, .proc = inListener, .data = inClientData});
}

OSStatus
AudioObjectRemovePropertyListener(AudioObjectID inObjectID, const AudioObjectPropertyAddress *inAddress,
                                  AudioObjectPropertyListenerProc inListener, void *inClientData)
{
    if (!inAddress || !inListener)
        return kAudioHardwareIllegalOperationError;
    return unlisten(&(Listener){.object = inObjectID, .address = *inAddress, .proc = inListener, .data = inClientData});
}

OSStatus
AudioObjectAddPropertyListenerBlock(AudioObjectID inObjectID, const AudioObjectPropertyAddress *inAddress,
                                    dispatch_queue_t inDispatchQueue, AudioObjectPropertyListenerBlock inListener)
{
    if (!inAddress || !inListener)
        return kAudioHardwareIllegalOperationError;
    Listener l = {.object = inObjectID, .address = *inAddress, .block = Block_copy(inListener), .queue = inDispatchQueue};
    l.given = inListener;
    if (inDispatchQueue)
        dispatch_retain(inDispatchQueue);
    OSStatus e = listen(&l);
    if (e) {
        Block_release(l.block);
        if (inDispatchQueue)
            dispatch_release(inDispatchQueue);
    }
    return e;
}

OSStatus
AudioObjectRemovePropertyListenerBlock(AudioObjectID inObjectID, const AudioObjectPropertyAddress *inAddress,
                                       dispatch_queue_t inDispatchQueue, AudioObjectPropertyListenerBlock inListener)
{
    if (!inAddress || !inListener)
        return kAudioHardwareIllegalOperationError;
    return unlisten(&(Listener){.object = inObjectID, .address = *inAddress, .given = inListener, .queue = inDispatchQueue});
}

void
AudioObjectShow(AudioObjectID inObjectID)
{
    AudioObjectPropertyAddress a = {kAudioObjectPropertyClass, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    AudioClassID class = 0;
    UInt32 size = sizeof class;
    if (AudioObjectGetPropertyData(inObjectID, &a, 0, NULL, &size, &class)) {
        printf("AudioObjectID: 0x%X, no such object\n", (unsigned)inObjectID);
        return;
    }
    CFStringRef name = NULL;
    char text[256] = "";
    size = sizeof name;
    a.mSelector = kAudioObjectPropertyName;
    if (!AudioObjectGetPropertyData(inObjectID, &a, 0, NULL, &size, &name) && name) {
        CFStringGetCString(name, text, sizeof text, kCFStringEncodingUTF8);
        CFRelease(name);
    }
    printf("AudioObjectID: 0x%X, class '%c%c%c%c', %s\n", (unsigned)inObjectID, (char)(class >> 24), (char)(class >> 16),
           (char)(class >> 8), (char)class, text);
}

OSStatus AudioHardwareUnload(void) { return kAudioHardwareNoError; }

/* --- aggregate devices and taps --- */

static OSStatus
create(uint32_t op, CFDictionaryRef plist, AudioObjectID *outID, OSStatus none)
{
    FinchAudioReply r;
    CFDataRef data = plist ? HALCopyPlistData(plist) : NULL;
    if (outID)
        *outID = kAudioObjectUnknown;
    if (!data)
        return kAudioHardwareIllegalOperationError;
    OSStatus e = HALRequest(op, 0, 0, NULL, NULL, 0, CFDataGetBytePtr(data), (uint32_t)CFDataGetLength(data), &r);
    CFRelease(data);
    if (!e && outID)
        *outID = (AudioObjectID)r.value;
    return e == HALNoServer ? none : e;
}

OSStatus
AudioHardwareCreateAggregateDevice(CFDictionaryRef description, AudioObjectID *outDeviceID)
{
    return create(FinchAudioCreateAggregate, description, outDeviceID, kAudioHardwareIllegalOperationError);
}

/* (what isn't an aggregate device or a tap is already gone, as Apple's says) */
OSStatus
AudioHardwareDestroyAggregateDevice(AudioObjectID device)
{
    OSStatus e = HALRequest(FinchAudioDestroyAggregate, 0, device, NULL, NULL, 0, NULL, 0, NULL);
    return e == HALNoServer || e == kAudioHardwareBadObjectError ? noErr : e;
}

OSStatus
AudioHardwareCreateProcessTap(void *description, AudioObjectID *outTapID)
{
    if (outTapID)
        *outTapID = kAudioObjectUnknown;
    if (!description)
        return kAudioHardwareIllegalOperationError;
    CFDictionaryRef plist = HALCopyTapPlist(description);
    OSStatus e = create(FinchAudioCreateTap, plist, outTapID, kAudioHardwareBadObjectError);
    CFRelease(plist);
    return e;
}

OSStatus
AudioHardwareDestroyProcessTap(AudioObjectID tapID)
{
    OSStatus e = HALRequest(FinchAudioDestroyTap, 0, tapID, NULL, NULL, 0, NULL, 0, NULL);
    return e == HALNoServer || e == kAudioHardwareBadObjectError ? noErr : e;
}

/* --- the older calls (AudioHardwareDeprecated.h), over the ones above --- */

static AudioObjectPropertyAddress
old_address(UInt32 selector, Boolean isInput, UInt32 channel)
{
    return (AudioObjectPropertyAddress){selector, isInput ? kAudioObjectPropertyScopeInput : kAudioObjectPropertyScopeOutput, channel};
}

static OSStatus
old_info(AudioObjectID object, AudioObjectPropertyAddress a, UInt32 *outSize, Boolean *outWritable, OSStatus bad)
{
    UInt32 size = 0;
    Boolean settable = false;
    OSStatus e = info(object, &a, 0, NULL, &size, &settable);
    if (outSize)
        *outSize = e ? 0 : size;
    if (outWritable)
        *outWritable = !e && settable;
    return e == kAudioHardwareBadObjectError ? bad : e;
}

static OSStatus
old_get(AudioObjectID object, AudioObjectPropertyAddress a, UInt32 *ioSize, void *outData, OSStatus bad)
{
    OSStatus e = AudioObjectGetPropertyData(object, &a, 0, NULL, ioSize, outData);
    if (e == kAudioHardwareBadObjectError && ioSize)
        *ioSize = 0;
    return e == kAudioHardwareBadObjectError ? bad : e;
}

static OSStatus
old_set(AudioObjectID object, AudioObjectPropertyAddress a, UInt32 size, const void *data, OSStatus bad)
{
    OSStatus e = AudioObjectSetPropertyData(object, &a, 0, NULL, size, data);
    return e == kAudioHardwareBadObjectError ? bad : e;
}

static OSStatus
old_listen(bool add, AudioObjectID object, AudioObjectPropertyAddress a, int kind, void *proc, void *data, OSStatus bad)
{
    Listener l = {.object = object, .address = a, .old = proc, .data = data, .kind = kind};
    if (!proc)
        return kAudioHardwareIllegalOperationError;
    OSStatus e = add ? listen(&l) : unlisten(&l);
    return e == kAudioHardwareBadObjectError ? bad : e;
}

OSStatus
AudioHardwareGetPropertyInfo(AudioHardwarePropertyID inPropertyID, UInt32 *outSize, Boolean *outWritable)
{
    return old_info(kAudioObjectSystemObject, (AudioObjectPropertyAddress){inPropertyID, kAudioObjectPropertyScopeGlobal, 0}, outSize,
                    outWritable, kAudioHardwareBadObjectError);
}

OSStatus
AudioHardwareGetProperty(AudioHardwarePropertyID inPropertyID, UInt32 *ioPropertyDataSize, void *outPropertyData)
{
    return old_get(kAudioObjectSystemObject, (AudioObjectPropertyAddress){inPropertyID, kAudioObjectPropertyScopeGlobal, 0},
                   ioPropertyDataSize, outPropertyData, kAudioHardwareBadObjectError);
}

OSStatus
AudioHardwareSetProperty(AudioHardwarePropertyID propertyID, UInt32 dataSize, const void *data)
{
    return old_set(kAudioObjectSystemObject, (AudioObjectPropertyAddress){propertyID, kAudioObjectPropertyScopeGlobal, 0}, dataSize,
                   data, kAudioHardwareBadObjectError);
}

OSStatus
AudioHardwareAddPropertyListener(AudioHardwarePropertyID inPropertyID, AudioHardwarePropertyListenerProc inProc, void *inClientData)
{
    return old_listen(true, kAudioObjectSystemObject, (AudioObjectPropertyAddress){inPropertyID, kAudioObjectPropertyScopeGlobal, 0},
                      OldHardware, (void *)inProc, inClientData, kAudioHardwareBadObjectError);
}

OSStatus
AudioHardwareRemovePropertyListener(AudioHardwarePropertyID inPropertyID, AudioHardwarePropertyListenerProc inProc)
{
    return old_listen(false, kAudioObjectSystemObject, (AudioObjectPropertyAddress){inPropertyID, kAudioObjectPropertyScopeGlobal, 0},
                      OldHardware, (void *)inProc, NULL, kAudioHardwareBadObjectError);
}

/* (listeners are called on a queue, whatever the run loop does: a source has nothing to wait for) */
OSStatus AudioHardwareAddRunLoopSource(CFRunLoopSourceRef inRunLoopSource) { return kAudioHardwareNoError; }
OSStatus AudioHardwareRemoveRunLoopSource(CFRunLoopSourceRef inRunLoopSource) { return kAudioHardwareNoError; }

OSStatus
AudioDeviceGetPropertyInfo(AudioDeviceID device, UInt32 channel, Boolean isInput, AudioDevicePropertyID propertyID, UInt32 *outSize,
                           Boolean *outWritable)
{
    return old_info(device, old_address(propertyID, isInput, channel), outSize, outWritable, kAudioHardwareBadDeviceError);
}

OSStatus
AudioDeviceGetProperty(AudioDeviceID device, UInt32 channel, Boolean isInput, AudioDevicePropertyID propertyID, UInt32 *ioSize,
                       void *outData)
{
    return old_get(device, old_address(propertyID, isInput, channel), ioSize, outData, kAudioHardwareBadDeviceError);
}

OSStatus
AudioDeviceSetProperty(AudioDeviceID device, const AudioTimeStamp *when, UInt32 channel, Boolean isInput,
                       AudioDevicePropertyID propertyID, UInt32 size, const void *data)
{
    return old_set(device, old_address(propertyID, isInput, channel), size, data, kAudioHardwareBadDeviceError);
}

OSStatus
AudioDeviceAddPropertyListener(AudioDeviceID device, UInt32 channel, Boolean isInput, AudioDevicePropertyID propertyID,
                               AudioDevicePropertyListenerProc proc, void *data)
{
    AudioObjectPropertyAddress a = old_address(propertyID, isInput, channel);
    a.mScope = kAudioObjectPropertyScopeWildcard; /* (the device's own are told as global ones) */
    return old_listen(true, device, a, OldDevice, (void *)proc, data, kAudioHardwareBadDeviceError);
}

OSStatus
AudioDeviceRemovePropertyListener(AudioDeviceID device, UInt32 channel, Boolean isInput, AudioDevicePropertyID propertyID,
                                  AudioDevicePropertyListenerProc proc)
{
    AudioObjectPropertyAddress a = old_address(propertyID, isInput, channel);
    a.mScope = kAudioObjectPropertyScopeWildcard;
    return old_listen(false, device, a, OldDevice, (void *)proc, NULL, kAudioHardwareBadDeviceError);
}

OSStatus
AudioStreamGetPropertyInfo(AudioStreamID stream, UInt32 channel, AudioDevicePropertyID propertyID, UInt32 *outSize, Boolean *outWritable)
{
    return old_info(stream, (AudioObjectPropertyAddress){propertyID, kAudioObjectPropertyScopeGlobal, channel}, outSize, outWritable,
                    kAudioHardwareBadStreamError);
}

OSStatus
AudioStreamGetProperty(AudioStreamID stream, UInt32 channel, AudioDevicePropertyID propertyID, UInt32 *ioSize, void *outData)
{
    return old_get(stream, (AudioObjectPropertyAddress){propertyID, kAudioObjectPropertyScopeGlobal, channel}, ioSize, outData,
                   kAudioHardwareBadStreamError);
}

OSStatus
AudioStreamSetProperty(AudioStreamID stream, const AudioTimeStamp *when, UInt32 channel, AudioDevicePropertyID propertyID, UInt32 size,
                       const void *data)
{
    return old_set(stream, (AudioObjectPropertyAddress){propertyID, kAudioObjectPropertyScopeGlobal, channel}, size, data,
                   kAudioHardwareBadStreamError);
}

OSStatus
AudioStreamAddPropertyListener(AudioStreamID stream, UInt32 channel, AudioDevicePropertyID propertyID,
                               AudioStreamPropertyListenerProc proc, void *data)
{
    return old_listen(true, stream, (AudioObjectPropertyAddress){propertyID, kAudioObjectPropertyScopeGlobal, channel}, OldStream,
                      (void *)proc, data, kAudioHardwareBadStreamError);
}

OSStatus
AudioStreamRemovePropertyListener(AudioStreamID stream, UInt32 channel, AudioDevicePropertyID propertyID,
                                  AudioStreamPropertyListenerProc proc)
{
    return old_listen(false, stream, (AudioObjectPropertyAddress){propertyID, kAudioObjectPropertyScopeGlobal, channel}, OldStream,
                      (void *)proc, NULL, kAudioHardwareBadStreamError);
}

/* --- the host clock --- */

UInt64 AudioGetCurrentHostTime(void) { return mach_absolute_time(); }

static mach_timebase_info_data_t
host_timebase(void)
{
    mach_timebase_info_data_t info = {1, 1};
    mach_timebase_info(&info);
    return info;
}

Float64 AudioGetHostClockFrequency(void)
{
    mach_timebase_info_data_t info = host_timebase();
    return 1000000000.0 * (Float64)info.denom / (Float64)info.numer;
}

UInt32 AudioGetHostClockMinimumTimeDelta(void) { return 1; }

UInt64 AudioConvertHostTimeToNanos(UInt64 hostTime)
{
    mach_timebase_info_data_t info = host_timebase();
    __uint128_t value = (__uint128_t)hostTime * info.numer / info.denom;
    return value > UINT64_MAX ? UINT64_MAX : (UInt64)value;
}

UInt64 AudioConvertNanosToHostTime(UInt64 nanos)
{
    mach_timebase_info_data_t info = host_timebase();
    __uint128_t value = (__uint128_t)nanos * info.denom / info.numer;
    return value > UINT64_MAX ? UINT64_MAX : (UInt64)value;
}
