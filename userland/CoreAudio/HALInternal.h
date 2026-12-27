/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* What CoreAudio's files share: the connection to finch-audiod and the devices' IO. */
#ifndef FINCH_HAL_INTERNAL_H
#define FINCH_HAL_INTERNAL_H
#include "../coreaudiod/FinchAudioProtocol.h"
#include <CoreFoundation/CoreFoundation.h>
#include <stdbool.h>

#define HIDDEN __attribute__((visibility("hidden")))

/* HALConnection.c. A request to the server; reply (which may be NULL) gets the answer, its port
   the caller's. HALNoServer: there's no audio server, and so no devices. */
enum { HALNoServer = 1 };
HIDDEN OSStatus HALRequest(uint32_t op, uint32_t mode, AudioObjectID object, const AudioObjectPropertyAddress *address,
                           const void *qualifier, uint32_t qualifierSize, const void *data, uint32_t dataSize,
                           FinchAudioReply *reply);
HIDDEN CFDataRef HALCopyPlistData(CFTypeRef plist);

/* AudioHardware.c. Calls the listeners of a property (on the notification queue). */
HIDDEN void HALNotify(AudioObjectID object, const AudioObjectPropertyAddress *address);
HIDDEN void HALPropertyChanged(AudioObjectID object, const AudioObjectPropertyAddress *address);
HIDDEN dispatch_queue_t HALNotificationQueue(void);
HIDDEN bool HALIsDevice(AudioObjectID device);
HIDDEN _Atomic bool HALProcessSilent, HALProcessDeaf; /* the program's own output and input mutes */

/* HALDevice.c: the properties of a device that belong to this program. known is false for others. */
HIDDEN OSStatus HALDeviceProperty(AudioObjectID device, const AudioObjectPropertyAddress *address, bool set, UInt32 *size,
                                  void *data, bool *known, Boolean *settable);
HIDDEN void HALDeviceChanged(AudioObjectID device, AudioObjectPropertySelector selector);
HIDDEN void HALServerDied(void);

/* CATapDescription.m */
HIDDEN CFDictionaryRef HALCopyTapPlist(void *description);
HIDDEN void *HALCreateTapDescription(CFDictionaryRef plist);
#endif
