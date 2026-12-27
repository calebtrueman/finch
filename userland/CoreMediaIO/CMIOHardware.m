/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The DAL: cameras as objects with properties. Finch has no camera driver, so the system
 * object is the only object there is, and it answers as Apple's does on a machine where
 * nothing is plugged in.
 */
#import <CoreMediaIO/CMIOHardware.h>
#import <CoreMediaIO/CMIOHardwarePlugIn.h>
#import <CoreAudio/CoreAudioTypes.h>
#import <Foundation/Foundation.h>
#import <os/lock.h>

static dispatch_queue_t default_queue(void) { return dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0); }

static bool exists(CMIOObjectID object) { return object == kCMIOObjectSystemObject; }

/* The settable properties. They only hold what was set: there's no device to act on. */
enum { DefaultInput, DefaultOutput, SleepingAllowed, UnloadingAllowed, SettingCount };
static UInt32 settings[SettingCount] = {[SleepingAllowed] = 1};
static UInt32 allow_screen_capture, allow_wireless_screen_capture;

typedef enum { Number, String, NoObjects, DeviceForUID, PlugInForBundleID } Kind;

typedef struct {
    CMIOObjectPropertySelector selector;
    Kind kind;
    UInt32 fixed;           /* a Number's value, when there's no storage */
    UInt32 *storage;        /* and where a settable one is kept */
    enum { Plain, YesNo, OnlyOne } values; /* any; 0 or 1; 0 for all but 1 */
    bool notifies;
    bool leaves_used_alone; /* Apple's doesn't say how much it wrote for these */
} Property;

static const Property properties[] = {
    {'clas', Number, kCMIOSystemObjectClassID, NULL, Plain, false, false},
    {'stdv', Number, kCMIOObjectUnknown, NULL, Plain, false, false},
    {'oplg', String, 0, NULL, Plain, false, false},
    {'ownd', NoObjects, 0, NULL, Plain, false, false},
    {'dev#', NoObjects, 0, NULL, Plain, false, false},
    {'dIn ', Number, 0, &settings[DefaultInput], Plain, true, false},
    {'dOut', Number, 0, &settings[DefaultOutput], Plain, true, false},
    {'duid', DeviceForUID, 0, NULL, Plain, false, false},
    {'pibi', PlugInForBundleID, 0, NULL, Plain, false, true},
    {'main', Number, 1, NULL, YesNo, false, true},
    {'mast', Number, 1, NULL, YesNo, false, true},
    {'inot', Number, 0, NULL, YesNo, false, true},
    {'slep', Number, 0, &settings[SleepingAllowed], YesNo, true, false},
    {'unld', Number, 0, &settings[UnloadingAllowed], YesNo, true, false},
    {'user', Number, 1, NULL, YesNo, false, false},
    {'sbys', Number, 0, NULL, YesNo, false, true},
    {'yes ', Number, 0, &allow_screen_capture, OnlyOne, false, true},
    {'wscd', Number, 0, &allow_wireless_screen_capture, OnlyOne, false, true},
};

static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;

static const Property *find(const CMIOObjectPropertyAddress *address) {
    for (size_t i = 0; i < sizeof properties / sizeof *properties; i++)
        if (properties[i].selector == address->mSelector) return &properties[i];
    return NULL;
}

static UInt32 size_of(const Property *property) {
    switch (property->kind) {
        case String: return sizeof(CFStringRef);
        case NoObjects: return 0;
        case DeviceForUID:
        case PlugInForBundleID: return sizeof(AudioValueTranslation);
        default: return sizeof(UInt32);
    }
}

#pragma mark Listeners

@interface CMIOFinchListener : NSObject {
@public
    CMIOObjectPropertyAddress address;
    CMIOObjectPropertyListenerProc proc;
    void *client;
    dispatch_queue_t queue;
    CMIOObjectPropertyListenerBlock block;
}
@end
@implementation CMIOFinchListener
@end

static NSMutableArray<CMIOFinchListener *> *listeners;

static bool same_address(const CMIOObjectPropertyAddress *a, const CMIOObjectPropertyAddress *b) {
    return a->mSelector == b->mSelector && a->mScope == b->mScope && a->mElement == b->mElement;
}

static bool wants(const CMIOObjectPropertyAddress *listened, const CMIOObjectPropertyAddress *changed) {
    return (listened->mSelector == changed->mSelector || listened->mSelector == kCMIOObjectPropertySelectorWildcard)
        && (listened->mScope == changed->mScope || listened->mScope == kCMIOObjectPropertyScopeWildcard)
        && (listened->mElement == changed->mElement || listened->mElement == kCMIOObjectPropertyElementWildcard);
}

/* Functions are called here and now, blocks on their queue. */
static void tell_listeners(CMIOObjectPropertySelector selector) {
    CMIOObjectPropertyAddress changed = {selector, kCMIOObjectPropertyScopeGlobal, kCMIOObjectPropertyElementMain};
    os_unfair_lock_lock(&lock);
    NSArray<CMIOFinchListener *> *all = [listeners copy];
    os_unfair_lock_unlock(&lock);
    for (CMIOFinchListener *listener in all) {
        if (!wants(&listener->address, &changed)) continue;
        if (listener->proc) {
            listener->proc(kCMIOObjectSystemObject, 1, &changed, listener->client);
        } else {
            CMIOObjectPropertyListenerBlock block = listener->block;
            dispatch_async(listener->queue, ^{
                CMIOObjectPropertyAddress address = changed;
                block(1, &address);
            });
        }
    }
}

static void add(CMIOFinchListener *listener) {
    if (!listeners) listeners = [NSMutableArray new];
    [listeners addObject:listener];
}

OSStatus CMIOObjectAddPropertyListener(CMIOObjectID object, const CMIOObjectPropertyAddress *address,
                                       CMIOObjectPropertyListenerProc proc, void *client) {
    if (!address || !proc) return kCMIOHardwareIllegalOperationError;
    if (!exists(object)) return kCMIOHardwareBadObjectError;
    CMIOFinchListener *listener = [CMIOFinchListener new];
    listener->address = *address;
    listener->proc = proc;
    listener->client = client;
    OSStatus status = kCMIOHardwareNoError;
    os_unfair_lock_lock(&lock);
    for (CMIOFinchListener *other in listeners)
        if (other->proc == proc && other->client == client && same_address(&other->address, address))
            status = kCMIOHardwareIllegalOperationError;
    if (!status) add(listener);
    os_unfair_lock_unlock(&lock);
    return status;
}

OSStatus CMIOObjectRemovePropertyListener(CMIOObjectID object, const CMIOObjectPropertyAddress *address,
                                          CMIOObjectPropertyListenerProc proc, void *client) {
    if (!address || !proc) return kCMIOHardwareIllegalOperationError;
    if (!exists(object)) return kCMIOHardwareBadDeviceError;
    os_unfair_lock_lock(&lock);
    for (NSUInteger i = listeners.count; i-- > 0;) {
        CMIOFinchListener *other = listeners[i];
        if (other->proc == proc && other->client == client && same_address(&other->address, address))
            [listeners removeObjectAtIndex:i];
    }
    os_unfair_lock_unlock(&lock);
    return kCMIOHardwareNoError;
}

OSStatus CMIOObjectAddPropertyListenerBlock(CMIOObjectID object, const CMIOObjectPropertyAddress *address,
                                            dispatch_queue_t queue, CMIOObjectPropertyListenerBlock block) {
    if (!address || !block) return kCMIOHardwareIllegalOperationError;
    if (!exists(object)) return kCMIOHardwareBadObjectError;
    CMIOFinchListener *listener = [CMIOFinchListener new];
    listener->address = *address;
    listener->queue = queue ?: default_queue();
    listener->block = [block copy];
    OSStatus status = kCMIOHardwareNoError;
    os_unfair_lock_lock(&lock);
    for (CMIOFinchListener *other in listeners)
        if (other->block == listener->block && other->queue == listener->queue && same_address(&other->address, address))
            status = kCMIOHardwareIllegalOperationError;
    if (!status) add(listener);
    os_unfair_lock_unlock(&lock);
    return status;
}

OSStatus CMIOObjectRemovePropertyListenerBlock(CMIOObjectID object, const CMIOObjectPropertyAddress *address,
                                               dispatch_queue_t queue, CMIOObjectPropertyListenerBlock block) {
    if (!address || !block) return kCMIOHardwareIllegalOperationError;
    if (!exists(object)) return kCMIOHardwareBadObjectError;
    dispatch_queue_t used = queue ?: default_queue();
    os_unfair_lock_lock(&lock);
    for (NSUInteger i = listeners.count; i-- > 0;) {
        CMIOFinchListener *other = listeners[i];
        if (other->block == block && other->queue == used && same_address(&other->address, address))
            [listeners removeObjectAtIndex:i];
    }
    os_unfair_lock_unlock(&lock);
    return kCMIOHardwareNoError;
}

#pragma mark Properties

void CMIOObjectShow(CMIOObjectID object) {
    if (!exists(object)) return;
    printf("CMIOObjectID:\t0x%x\n\tClass:\t\tCMIO System Object\n\tName:\t\tThe CMIO System Object\n", object);
}

Boolean CMIOObjectHasProperty(CMIOObjectID object, const CMIOObjectPropertyAddress *address) {
    return address && exists(object) && find(address);
}

OSStatus CMIOObjectIsPropertySettable(CMIOObjectID object, const CMIOObjectPropertyAddress *address, Boolean *settable) {
    if (!address || !settable) return kCMIOHardwareIllegalOperationError;
    *settable = false;
    if (!exists(object)) return kCMIOHardwareBadObjectError;
    const Property *property = find(address);
    if (!property) return kCMIOHardwareUnknownPropertyError;
    *settable = property->storage != NULL;
    return kCMIOHardwareNoError;
}

OSStatus CMIOObjectGetPropertyDataSize(CMIOObjectID object, const CMIOObjectPropertyAddress *address,
                                       UInt32 qualifier_size, const void *qualifier, UInt32 *size) {
    if (!address || !size) return kCMIOHardwareIllegalOperationError;
    *size = 0;
    if (!exists(object)) return kCMIOHardwareBadObjectError;
    const Property *property = find(address);
    if (!property) return kCMIOHardwareUnknownPropertyError;
    *size = size_of(property);
    return kCMIOHardwareNoError;
}

/* Looks an object up by name. No device or plug-in has any, so the answer is always 0. */
static OSStatus translate(AudioValueTranslation *translation) {
    if (translation->mInputDataSize != sizeof(CFStringRef) || !translation->mInputData
        || translation->mOutputDataSize != sizeof(CMIOObjectID) || !translation->mOutputData)
        return kCMIOHardwareBadPropertySizeError;
    *(CMIOObjectID *)translation->mOutputData = kCMIOObjectUnknown;
    return kCMIOHardwareNoError;
}

static OSStatus read_property(const Property *property, UInt32 size, UInt32 *used, void *data) {
    if (property->kind == NoObjects) {
        *used = 0;
        return kCMIOHardwareNoError;
    }
    if (size != size_of(property))
        return property->selector == 'user' ? kCMIOHardwareIllegalOperationError : kCMIOHardwareBadPropertySizeError;
    if (property->kind == DeviceForUID || property->kind == PlugInForBundleID) {
        OSStatus status = translate(data);
        if (status) return status;
    } else if (property->kind == String) {
        *(CFStringRef *)data = CFSTR("com.apple.cmio.CMIO");
    } else {
        os_unfair_lock_lock(&lock);
        *(UInt32 *)data = property->storage ? *property->storage : property->fixed;
        os_unfair_lock_unlock(&lock);
    }
    if (!property->leaves_used_alone) *used = size;
    return kCMIOHardwareNoError;
}

OSStatus CMIOObjectGetPropertyData(CMIOObjectID object, const CMIOObjectPropertyAddress *address,
                                   UInt32 qualifier_size, const void *qualifier, UInt32 size,
                                   UInt32 *used, void *data) {
    if (!address || !used || !data) return kCMIOHardwareIllegalOperationError;
    const Property *property = exists(object) ? find(address) : NULL;
    OSStatus status = !exists(object) ? kCMIOHardwareBadObjectError
        : property ? read_property(property, size, used, data) : kCMIOHardwareUnknownPropertyError;
    if (status) {
        *used = 0;
        memset(data, 0, size);
    }
    return status;
}

OSStatus CMIOObjectSetPropertyData(CMIOObjectID object, const CMIOObjectPropertyAddress *address,
                                   UInt32 qualifier_size, const void *qualifier, UInt32 size,
                                   const void *data) {
    if (!address || !data) return kCMIOHardwareIllegalOperationError;
    if (!exists(object)) return kCMIOHardwareBadObjectError;
    const Property *property = find(address);
    if (!property) return kCMIOHardwareUnknownPropertyError;
    if (!property->storage) return kCMIOHardwareIllegalOperationError;
    if (size != sizeof(UInt32)) return kCMIOHardwareBadPropertySizeError;
    UInt32 value = *(const UInt32 *)data;
    os_unfair_lock_lock(&lock);
    *property->storage = property->values == Plain ? value : property->values == YesNo ? value != 0 : value == 1;
    os_unfair_lock_unlock(&lock);
    if (property->notifies) tell_listeners(property->selector);
    return kCMIOHardwareNoError;
}

#pragma mark Devices and streams

/* None of these can be reached with a valid object, since no device or stream exists. */
OSStatus CMIODeviceStartStream(CMIODeviceID device, CMIOStreamID stream) {
    return kCMIOHardwareBadStreamError;
}
OSStatus CMIODeviceStopStream(CMIODeviceID device, CMIOStreamID stream) {
    return kCMIOHardwareBadStreamError;
}
OSStatus CMIODeviceProcessAVCCommand(CMIODeviceID device, CMIODeviceAVCCommand *command) {
    return kCMIOHardwareBadStreamError;
}
OSStatus CMIODeviceProcessRS422Command(CMIODeviceID device, CMIODeviceRS422Command *command) {
    return kCMIOHardwareBadStreamError;
}
OSStatus CMIOStreamCopyBufferQueue(CMIOStreamID stream, CMIODeviceStreamQueueAlteredProc altered,
                                   void *context, CMSimpleQueueRef *queue) {
    return kCMIOHardwareBadStreamError;
}
OSStatus CMIOStreamDeckPlay(CMIOStreamID stream) { return kCMIOHardwareBadStreamError; }
OSStatus CMIOStreamDeckStop(CMIOStreamID stream) { return kCMIOHardwareBadStreamError; }
OSStatus CMIOStreamDeckJog(CMIOStreamID stream, SInt32 speed) { return kCMIOHardwareBadStreamError; }
OSStatus CMIOStreamDeckCueTo(CMIOStreamID stream, UInt64 frame, Boolean play) {
    return kCMIOHardwareBadStreamError;
}

#pragma mark Plug-ins

/* These are for plug-ins the DAL has loaded. It loads none (as Apple's by default), so the
 * caller can't be one. */
OSStatus CMIOObjectCreate(CMIOHardwarePlugInRef plug_in, CMIOObjectID owner,
                          CMIOClassID class_id, CMIOObjectID *object) {
    if (object) *object = kCMIOObjectUnknown;
    return kCMIOHardwareIllegalOperationError;
}
OSStatus CMIOObjectsPublishedAndDied(CMIOHardwarePlugInRef plug_in, CMIOObjectID owner,
                                     UInt32 published_count, const CMIOObjectID published[],
                                     UInt32 dead_count, const CMIOObjectID dead[]) {
    return kCMIOHardwareIllegalOperationError;
}
OSStatus CMIOObjectPropertiesChanged(CMIOHardwarePlugInRef plug_in, CMIOObjectID object,
                                     UInt32 count, const CMIOObjectPropertyAddress addresses[]) {
    return kCMIOHardwareIllegalOperationError;
}
