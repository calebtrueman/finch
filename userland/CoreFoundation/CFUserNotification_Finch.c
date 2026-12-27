/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * CFUserNotification: an alert for a program without a user interface of its own. The alert
 * is shown by another process, macOS's UserNotificationCenter or Finch's
 * (userland/usernotificationcenter), over the same messages, so either serves either:
 *
 * - Service com.apple.UNCUserNotification (".session.<id>" for the SessionID in the
 *   dictionary). A message is a Mach header, a zero word and an XML property list. Its id is
 *   the caller's flags, with 0x10 to update and 0x8 to cancel; its reply port, a send-once
 *   right, is for the answer (none for a notice).
 * - The property list is the caller's dictionary, with Token (the process id over a count,
 *   which names the alert), Timeout in whole seconds, AlertSource (the process's name), and
 *   IconPath, SoundPath, LocalizationPath and HelpBundlePath for the URLs.
 * - The answer's id is the response flags, and its property list the response dictionary.
 *   If the agent goes away the send-once notification takes the answer's place.
 */
#include <CoreFoundation/CoreFoundation.h>
#include <dispatch/dispatch.h>
#include <mach/mach.h>
#include <servers/bootstrap.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "CFInternal.h"
#include "CFRuntime_Internal.h"

#define FINCH_EXPORT __attribute__((visibility("default")))
#define SERVICE "com.apple.UNCUserNotification"
#define OUT_OF_MEMORY 0xC00C
#define CANCEL_FLAG 0x8
#define UPDATE_FLAG 0x10
#define ANSWER_SIZE 0x4000

extern kern_return_t bootstrap_look_up2(mach_port_t, const char *, mach_port_t *, pid_t, uint64_t);
extern CFStringRef _CFProcessNameString(void);

typedef struct {
    mach_msg_header_t header;
    uint32_t zero;
    unsigned char body[];
} Message;
#define BODY offsetof(Message, body)

struct __CFUserNotification {
    CFRuntimeBase base;
    mach_port_t reply_port;   /* none once answered */
    SInt32 token;
    CFStringRef session;
    CFDictionaryRef response;
    CFMachPortRef watched;    /* the reply port in a run loop */
    CFUserNotificationCallBack callout;
};

static void
drop_port(CFUserNotificationRef n)
{
    if (n->watched) {
        CFMachPortInvalidate(n->watched);
        CFRelease(n->watched);
        n->watched = NULL;
    }
    if (n->reply_port)
        mach_port_mod_refs(mach_task_self(), n->reply_port, MACH_PORT_RIGHT_RECEIVE, -1);
    n->reply_port = MACH_PORT_NULL;
}

static void
finalize(CFTypeRef cf)
{
    CFUserNotificationRef n = (CFUserNotificationRef)cf;
    drop_port(n);
    if (n->session) CFRelease(n->session);
    if (n->response) CFRelease(n->response);
}

static CFStringRef
copy_description(CFTypeRef cf)
{
    return CFStringCreateWithFormat(kCFAllocatorSystemDefault, NULL, CFSTR("<CFUserNotification %p>"), cf);
}

static const CFRuntimeClass notification_class = {
    .className = "CFUserNotification",
    .finalize = finalize,
    .copyDebugDesc = copy_description,
};

FINCH_EXPORT CFTypeID
CFUserNotificationGetTypeID(void)
{
    static CFTypeID type;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ type = _CFRuntimeRegisterClass(&notification_class); });
    return type;
}

static void
copy_entry(const void *key, const void *value, void *context)
{
    if (CFGetTypeID(key) == CFStringGetTypeID())
        CFDictionarySetValue(context, key, value);
}

/* The agent gets paths, not URLs. */
static void
url_to_path(CFMutableDictionaryRef d, CFStringRef url_key, CFStringRef path_key)
{
    CFTypeRef url = CFDictionaryGetValue(d, url_key);
    if (!url || CFGetTypeID(url) != CFURLGetTypeID())
        return;
    CFURLRef absolute = CFURLCopyAbsoluteURL(url);
    CFStringRef path = CFURLCopyFileSystemPath(absolute, kCFURLPOSIXPathStyle);
    CFDictionaryRemoveValue(d, url_key);
    if (path) {
        CFDictionaryAddValue(d, path_key, path);
        CFRelease(path);
    }
    CFRelease(absolute);
}

static void
add_number(CFMutableDictionaryRef d, CFStringRef key, SInt32 value)
{
    CFNumberRef n = CFNumberCreate(NULL, kCFNumberSInt32Type, &value);
    CFDictionaryAddValue(d, key, n);
    CFRelease(n);
}

static CFDataRef
copy_request(SInt32 token, CFTimeInterval timeout, CFDictionaryRef dictionary)
{
    CFMutableDictionaryRef d = CFDictionaryCreateMutable(NULL, 0, &kCFCopyStringDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    if (dictionary)
        CFDictionaryApplyFunction(dictionary, copy_entry, d);
    CFStringRef name = _CFProcessNameString();
    if (name)
        CFDictionaryAddValue(d, CFSTR("AlertSource"), name);
    add_number(d, CFSTR("Token"), token);
    add_number(d, CFSTR("Timeout"), timeout > 0 && timeout < INT32_MAX ? (SInt32)timeout : 0);
    url_to_path(d, kCFUserNotificationIconURLKey, CFSTR("IconPath"));
    url_to_path(d, kCFUserNotificationSoundURLKey, CFSTR("SoundPath"));
    url_to_path(d, kCFUserNotificationLocalizationURLKey, CFSTR("LocalizationPath"));
    url_to_path(d, CFSTR("HelpBundleURL"), CFSTR("HelpBundlePath"));
    CFDataRef data = CFPropertyListCreateData(NULL, d, kCFPropertyListXMLFormat_v1_0, 0, NULL);
    CFRelease(d);
    return data;
}

static SInt32
send_request(CFStringRef session, mach_port_t reply_port, SInt32 token, CFTimeInterval timeout, CFOptionFlags flags, CFDictionaryRef dictionary)
{
    char service[64] = SERVICE, id[64 - sizeof SERVICE - 8];
    if (session) {
        CFIndex used = 0;
        CFStringGetBytes(session, CFRangeMake(0, CFStringGetLength(session)), kCFStringEncodingUTF8, 0, false, (UInt8 *)id, sizeof id - 1, &used);
        id[used] = 0;
        strlcat(service, ".session.", sizeof service);
        strlcat(service, id, sizeof service);
    }
    mach_port_t bootstrap = MACH_PORT_NULL, agent = MACH_PORT_NULL;
    kern_return_t r = task_get_special_port(mach_task_self(), TASK_BOOTSTRAP_PORT, &bootstrap);
    if (r || !bootstrap)
        return r;
    r = bootstrap_look_up2(bootstrap, service, &agent, 0, 0);
    mach_port_deallocate(mach_task_self(), bootstrap);
    if (r || !agent)
        return r;
    CFDataRef data = copy_request(token, timeout, dictionary);
    r = OUT_OF_MEMORY;   /* (also Apple's answer to what isn't a property list) */
    if (data) {
        CFIndex length = CFDataGetLength(data);
        mach_msg_size_t size = (mach_msg_size_t)(BODY + ((length + 3) & ~3));
        Message *m = calloc(1, size);
        if (m) {
            m->header.msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, reply_port ? MACH_MSG_TYPE_MAKE_SEND_ONCE : 0);
            m->header.msgh_size = size;
            m->header.msgh_remote_port = agent;
            m->header.msgh_local_port = reply_port;
            m->header.msgh_id = (mach_msg_id_t)flags;
            CFDataGetBytes(data, CFRangeMake(0, length), m->body);
            r = mach_msg(&m->header, MACH_SEND_MSG | MACH_SEND_TIMEOUT, size, 0, MACH_PORT_NULL, 100, MACH_PORT_NULL);
            free(m);
        }
        CFRelease(data);
    }
    mach_port_deallocate(mach_task_self(), agent);
    return r;
}

static SInt32
next_token(void)
{
    static _Atomic uint16_t count;
    return (SInt32)((uint32_t)getpid() << 16 | atomic_fetch_add(&count, 1));
}

static void
log_unshown(CFDictionaryRef d)
{
    if (d)
        CFLog(kCFLogLevelError, CFSTR("%@:  %@"), CFDictionaryGetValue(d, kCFUserNotificationAlertHeaderKey), CFDictionaryGetValue(d, kCFUserNotificationAlertMessageKey));
}

FINCH_EXPORT CFUserNotificationRef
CFUserNotificationCreate(CFAllocatorRef allocator, CFTimeInterval timeout, CFOptionFlags flags, SInt32 *error, CFDictionaryRef dictionary)
{
    CFStringRef session = dictionary ? CFDictionaryGetValue(dictionary, CFSTR("SessionID")) : NULL;
    SInt32 token = next_token();
    mach_port_t port = MACH_PORT_NULL;
    CFUserNotificationRef n = NULL;
    SInt32 r = mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &port);
    if (!r)
        r = send_request(session, port, token, timeout, flags, dictionary);
    if (r) {
        log_unshown(dictionary);
    } else {
        n = (CFUserNotificationRef)_CFRuntimeCreateInstance(allocator, CFUserNotificationGetTypeID(), sizeof *n - sizeof(CFRuntimeBase), NULL);
        if (n) {
            n->reply_port = port;
            n->token = token;
            n->session = session ? CFStringCreateCopy(NULL, session) : NULL;
        } else {
            r = OUT_OF_MEMORY;
        }
    }
    if (!n && port)
        mach_port_mod_refs(mach_task_self(), port, MACH_PORT_RIGHT_RECEIVE, -1);
    if (error) *error = r;
    return n;
}

static CFOptionFlags
take_answer(CFUserNotificationRef n, const Message *m)
{
    if (m->header.msgh_size > BODY) {
        CFDataRef data = CFDataCreate(NULL, m->body, (CFIndex)(m->header.msgh_size - BODY));
        CFTypeRef response = CFPropertyListCreateWithData(NULL, data, kCFPropertyListImmutable, NULL, NULL);
        CFRelease(data);
        if (response && CFGetTypeID(response) == CFDictionaryGetTypeID())
            n->response = response;
        else if (response)
            CFRelease(response);
    }
    drop_port(n);
    return (CFOptionFlags)(CFIndex)m->header.msgh_id;
}

FINCH_EXPORT SInt32
CFUserNotificationReceiveResponse(CFUserNotificationRef n, CFTimeInterval timeout, CFOptionFlags *responseFlags)
{
    if (!n || !n->reply_port)
        return 0;
    Message *m = calloc(1, ANSWER_SIZE);
    if (!m)
        return OUT_OF_MEMORY;
    double milliseconds = timeout > 0 ? timeout * 1000 : 0;
    mach_msg_timeout_t limit = milliseconds < UINT32_MAX ? (mach_msg_timeout_t)milliseconds : 0;
    SInt32 r = mach_msg(&m->header, MACH_RCV_MSG | (limit ? MACH_RCV_TIMEOUT : 0), 0, ANSWER_SIZE, n->reply_port, limit, MACH_PORT_NULL);
    if (!r) {
        CFOptionFlags flags = take_answer(n, m);
        if (responseFlags) *responseFlags = flags;
    }
    free(m);
    return r;
}

/* A string for index 0, or the string at an index of an array. */
FINCH_EXPORT CFStringRef
CFUserNotificationGetResponseValue(CFUserNotificationRef n, CFStringRef key, CFIndex idx)
{
    CFTypeRef value = n && n->response ? CFDictionaryGetValue(n->response, key) : NULL;
    if (!value)
        return NULL;
    if (CFGetTypeID(value) == CFStringGetTypeID())
        return idx ? NULL : value;
    if (CFGetTypeID(value) != CFArrayGetTypeID() || idx < 0 || idx >= CFArrayGetCount(value))
        return NULL;
    return CFArrayGetValueAtIndex(value, idx);
}

FINCH_EXPORT CFDictionaryRef
CFUserNotificationGetResponseDictionary(CFUserNotificationRef n)
{
    return n ? n->response : NULL;
}

FINCH_EXPORT SInt32
CFUserNotificationUpdate(CFUserNotificationRef n, CFTimeInterval timeout, CFOptionFlags flags, CFDictionaryRef dictionary)
{
    return n && n->reply_port ? send_request(n->session, MACH_PORT_NULL, n->token, timeout, flags | UPDATE_FLAG, dictionary) : 0;
}

FINCH_EXPORT SInt32
CFUserNotificationCancel(CFUserNotificationRef n)
{
    return n && n->reply_port ? send_request(n->session, MACH_PORT_NULL, n->token, 0, CANCEL_FLAG, NULL) : 0;
}

static void
answered(CFMachPortRef port, void *message, CFIndex size, void *info)
{
    (void)port, (void)size;
    CFUserNotificationRef n = info;
    CFRetain(n);
    CFOptionFlags flags = take_answer(n, message);
    n->callout(n, flags);
    CFRelease(n);
}

FINCH_EXPORT CFRunLoopSourceRef
CFUserNotificationCreateRunLoopSource(CFAllocatorRef allocator, CFUserNotificationRef n, CFUserNotificationCallBack callout, CFIndex order)
{
    if (!n)
        return NULL;
    if (callout && !n->watched && n->reply_port) {
        CFMachPortContext context = { .info = n };
        n->watched = CFMachPortCreateWithPort(NULL, n->reply_port, answered, &context, NULL);
    }
    if (!n->watched)
        return NULL;
    n->callout = callout;
    return CFMachPortCreateRunLoopSource(allocator, n->watched, order);
}

static CFMutableDictionaryRef
create_dictionary(CFURLRef icon, CFURLRef sound, CFURLRef localization, CFStringRef header, CFStringRef message, CFStringRef button)
{
    CFMutableDictionaryRef d = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    if (icon) CFDictionaryAddValue(d, kCFUserNotificationIconURLKey, icon);
    if (sound) CFDictionaryAddValue(d, kCFUserNotificationSoundURLKey, sound);
    if (localization) CFDictionaryAddValue(d, kCFUserNotificationLocalizationURLKey, localization);
    if (header) CFDictionaryAddValue(d, kCFUserNotificationAlertHeaderKey, header);
    if (message) CFDictionaryAddValue(d, kCFUserNotificationAlertMessageKey, message);
    if (button) CFDictionaryAddValue(d, kCFUserNotificationDefaultButtonTitleKey, button);
    return d;
}

FINCH_EXPORT SInt32
CFUserNotificationDisplayNotice(CFTimeInterval timeout, CFOptionFlags flags, CFURLRef iconURL, CFURLRef soundURL, CFURLRef localizationURL,
    CFStringRef alertHeader, CFStringRef alertMessage, CFStringRef defaultButtonTitle)
{
    CFDictionaryRef d = create_dictionary(iconURL, soundURL, localizationURL, alertHeader, alertMessage, defaultButtonTitle);
    SInt32 r = send_request(NULL, MACH_PORT_NULL, next_token(), timeout, flags, d);
    if (r)
        log_unshown(d);
    CFRelease(d);
    return r;
}

FINCH_EXPORT SInt32
CFUserNotificationDisplayAlert(CFTimeInterval timeout, CFOptionFlags flags, CFURLRef iconURL, CFURLRef soundURL, CFURLRef localizationURL,
    CFStringRef alertHeader, CFStringRef alertMessage, CFStringRef defaultButtonTitle, CFStringRef alternateButtonTitle, CFStringRef otherButtonTitle,
    CFOptionFlags *responseFlags)
{
    CFMutableDictionaryRef d = create_dictionary(iconURL, soundURL, localizationURL, alertHeader, alertMessage, defaultButtonTitle);
    if (alternateButtonTitle) CFDictionaryAddValue(d, kCFUserNotificationAlternateButtonTitleKey, alternateButtonTitle);
    if (otherButtonTitle) CFDictionaryAddValue(d, kCFUserNotificationOtherButtonTitleKey, otherButtonTitle);
    SInt32 r = 0;
    CFUserNotificationRef n = CFUserNotificationCreate(NULL, timeout, flags, &r, d);
    CFRelease(d);
    if (!n)
        return r;
    r = CFUserNotificationReceiveResponse(n, timeout, responseFlags);
    if (r == MACH_RCV_TIMED_OUT) {
        r = CFUserNotificationCancel(n);
        if (responseFlags) *responseFlags = kCFUserNotificationCancelResponse;
    }
    CFRelease(n);
    return r;
}
