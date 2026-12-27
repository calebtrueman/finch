/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * TCC.framework: what the user has allowed programs to do. Finch keeps no such decisions and asks for none yet, so
 * nothing is allowed here and, but for the camera and the microphone, nothing is refused either: a program finds that
 * nobody has decided. Those two are refused, as AVFoundation says, since there is no way to use them. The calls that
 * ask the user or change a decision aren't here. WebKit looks at this before it starts.
 */
#include <CoreFoundation/CoreFoundation.h>
#include <bsm/audit.h>
#include <xpc/xpc.h>

#define EXPORT __attribute__((visibility("default")))
#define SERVICE(name) EXPORT const CFStringRef name = CFSTR(#name);

SERVICE(kTCCServiceAccessibility)
SERVICE(kTCCServiceAddressBook)
SERVICE(kTCCServiceAppleEvents)
SERVICE(kTCCServiceCalendar)
SERVICE(kTCCServiceCamera)
SERVICE(kTCCServiceListenEvent)
SERVICE(kTCCServiceMicrophone)
SERVICE(kTCCServicePhotos)
SERVICE(kTCCServicePostEvent)
SERVICE(kTCCServiceReminders)
SERVICE(kTCCServiceScreenCapture)
SERVICE(kTCCServiceSpeechRecognition)
SERVICE(kTCCServiceSystemPolicyAllFiles)
SERVICE(kTCCServiceWebKitIntelligentTrackingPrevention)

enum { granted, denied, undecided }; /* TCCAccessPreflightResult */

EXPORT int TCCAccessPreflight(CFStringRef service, CFDictionaryRef options);
EXPORT int TCCAccessPreflightWithAuditToken(CFStringRef service, audit_token_t token, CFDictionaryRef options);
EXPORT Boolean TCCAccessCheckAuditToken(CFStringRef service, audit_token_t token, CFDictionaryRef options);
EXPORT xpc_object_t tcc_identity_create(int type, const char *identifier);

int
TCCAccessPreflight(CFStringRef service, CFDictionaryRef options)
{
    if (service && (CFEqual(service, kTCCServiceCamera) || CFEqual(service, kTCCServiceMicrophone)))
        return denied;
    return undecided;
}

int
TCCAccessPreflightWithAuditToken(CFStringRef service, audit_token_t token, CFDictionaryRef options)
{
    return TCCAccessPreflight(service, options);
}

Boolean
TCCAccessCheckAuditToken(CFStringRef service, audit_token_t token, CFDictionaryRef options)
{
    return TCCAccessPreflight(service, options) == granted;
}

/* Whom a decision is about: an object to pass on, which holds the kind of name and the name. */
xpc_object_t
tcc_identity_create(int type, const char *identifier)
{
    if (!identifier)
        return NULL;
    xpc_object_t identity = xpc_dictionary_create(NULL, NULL, 0);
    xpc_dictionary_set_int64(identity, "type", type);
    xpc_dictionary_set_string(identity, "identifier", identifier);
    return identity;
}
