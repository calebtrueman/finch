/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* The one header IOKitUser's HID library includes and Apple doesn't publish: saving a
 * manager's, device's or element's properties in preferences. Written from how the
 * published sources define and use these. */
#ifndef FINCH_IOHIDMANAGERPERSISTENTPROPERTIES_H
#define FINCH_IOHIDMANAGERPERSISTENTPROPERTIES_H

#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/hid/IOHIDDevice.h>
#include <IOKit/hid/IOHIDElement.h>
#include <IOKit/hid/IOHIDManager.h>

#define CFRELEASE_IF_NOT_NULL(object) do { if (object) { CFRelease(object); (object) = NULL; } } while (0)

/* The manager's own properties in the preferences. */
#define kIOHIDManagerKey "com.apple.iohidmanager"
/* A device's number in the preferences, a property of the device too. */
#define kIOHIDManagerUUIDKey "com.apple.iohidmanager.uuid"

/* Whose preferences to save in. */
typedef struct {
	CFStringRef applicationID, userName, hostName;
	IOOptionBits options;
} __IOHIDPropertyContext;

/* One property, for the functions applied to a set. */
typedef struct {
	CFStringRef key;
	CFTypeRef property;
} __IOHIDApplyPropertyToSetContext;

/* IOHIDManager.c */
CFStringRef __IOHIDManagerGetRootKey(void);
void __IOHIDManagerSaveProperties(IOHIDManagerRef manager, __IOHIDPropertyContext *context);
void __IOHIDManagerLoadProperties(IOHIDManagerRef manager);
void __IOHIDPropertySaveWithContext(CFStringRef key, CFPropertyListRef value, __IOHIDPropertyContext *context);
void __IOHIDPropertySaveToKeyWithSpecialKeys(CFDictionaryRef dictionary, CFStringRef key, CFStringRef *specialKeys,
    __IOHIDPropertyContext *context);
CFMutableDictionaryRef __IOHIDPropertyLoadDictionaryFromKey(CFStringRef key);
CFMutableDictionaryRef __IOHIDPropertyLoadFromKeyWithSpecialKeys(CFStringRef key, CFStringRef *specialKeys);

/* IOHIDDevice.c */
CFStringRef __IOHIDDeviceGetRootKey(IOHIDDeviceRef device);
CFStringRef __IOHIDDeviceGetUUIDKey(IOHIDDeviceRef device);
void __IOHIDDeviceSaveProperties(IOHIDDeviceRef device, __IOHIDPropertyContext *context);
void __IOHIDDeviceLoadProperties(IOHIDDeviceRef device);
void __IOHIDApplyPropertyToDeviceSet(const void *value, void *context);
void __IOHIDApplyPropertiesToDeviceFromDictionary(const void *key, const void *value, void *context);
void __IOHIDSaveDeviceSet(const void *value, void *context);

/* IOHIDElement.c */
CFStringRef __IOHIDElementGetRootKey(IOHIDElementRef element);
void __IOHIDElementSaveProperties(IOHIDElementRef element, __IOHIDPropertyContext *context);
void __IOHIDElementLoadProperties(IOHIDElementRef element);
void __IOHIDSaveElementSet(const void *value, void *context);
void __IOHIDLoadElementSet(const void *value, void *context);

#endif
