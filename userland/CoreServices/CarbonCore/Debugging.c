/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Debugging.h: components with options to be set by a debugger, assertions, and what errors are called. */
#include "CarbonCore_Finch.h"

#include <os/log.h>
#include <pthread.h>

struct option {
    SInt32 number;
    Str255 name;
    struct option *next;
};

struct component {
    OSType signature;
    Str255 name;
    DebugComponentCallbackUPP callback;
    struct option *options;
    struct component *next;
};

static struct component *components;
static DebugAssertOutputHandlerUPP output;
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;

static struct component *
component_of(OSType signature)
{
    struct component *each = components;
    while (each && each->signature != signature)
        each = each->next;
    return each;
}

OSStatus
NewDebugComponent(OSType signature, ConstStr255Param name, DebugComponentCallbackUPP callback)
{
    if (!name)
        return debuggingInvalidNameErr;
    if (!callback)
        return paramErr;
    pthread_mutex_lock(&lock);
    OSStatus error = component_of(signature) ? debuggingDuplicateSignatureErr : noErr;
    struct component *made = error ? NULL : calloc(1, sizeof *made), **end = &components;
    if (made) {
        made->signature = signature;
        memcpy(made->name, name, name[0] + 1);
        made->callback = callback;
        while (*end)
            end = &(*end)->next;
        *end = made;
    }
    pthread_mutex_unlock(&lock);
    return error;
}

OSStatus
NewDebugOption(OSType signature, SInt32 number, ConstStr255Param name)
{
    if (!name)
        return debuggingInvalidNameErr;
    pthread_mutex_lock(&lock);
    struct component *component = component_of(signature);
    OSStatus error = component ? noErr : debuggingInvalidSignatureErr;
    struct option **end = component ? &component->options : NULL;
    for (; end && *end; end = &(*end)->next)
        if ((*end)->number == number)
            error = debuggingDuplicateOptionErr;
    if (!error) {
        struct option *made = calloc(1, sizeof *made);
        made->number = number;
        memcpy(made->name, name, name[0] + 1);
        *end = made;
    }
    pthread_mutex_unlock(&lock);
    return error;
}

OSStatus
DisposeDebugComponent(OSType signature)
{
    pthread_mutex_lock(&lock);
    struct component **at = &components;
    while (*at && (*at)->signature != signature)
        at = &(*at)->next;
    struct component *gone = *at;
    if (gone)
        *at = gone->next;
    pthread_mutex_unlock(&lock);
    if (!gone)
        return debuggingInvalidSignatureErr;
    for (struct option *option = gone->options, *next; option; option = next) {
        next = option->next;
        free(option);
    }
    free(gone);
    return noErr;
}

OSStatus
GetDebugComponentInfo(UInt32 index, OSType *signature, Str255 name)
{
    pthread_mutex_lock(&lock);
    struct component *each = index ? components : NULL;
    for (UInt32 i = 1; each && i < index; i++)
        each = each->next;
    if (each && signature)
        *signature = each->signature;
    if (each && name)
        memcpy(name, each->name, each->name[0] + 1);
    pthread_mutex_unlock(&lock);
    return each ? noErr : debuggingInvalidSignatureErr;
}

OSStatus
GetDebugOptionInfo(UInt32 index, OSType signature, SInt32 *number, Str255 name, Boolean *setting)
{
    pthread_mutex_lock(&lock);
    struct component *component = component_of(signature);
    struct option *each = component && index ? component->options : NULL;
    for (UInt32 i = 1; each && i < index; i++)
        each = each->next;
    DebugComponentCallbackUPP callback = component ? component->callback : NULL;
    SInt32 which = each ? each->number : 0;
    if (each && name)
        memcpy(name, each->name, each->name[0] + 1);
    pthread_mutex_unlock(&lock);
    if (!component)
        return debuggingInvalidSignatureErr;
    if (!each)
        return debuggingNoMatchErr;
    if (number)
        *number = which;
    if (setting)
        callback(which, kGetDebugOption, setting);
    return noErr;
}

OSStatus
SetDebugOptionValue(OSType signature, SInt32 number, Boolean setting)
{
    pthread_mutex_lock(&lock);
    struct component *component = component_of(signature);
    struct option *each = component ? component->options : NULL;
    while (each && each->number != number)
        each = each->next;
    DebugComponentCallbackUPP callback = component ? component->callback : NULL;
    pthread_mutex_unlock(&lock);
    if (!component)
        return debuggingInvalidSignatureErr;
    if (!each)
        return debuggingInvalidOptionErr;
    callback(number, kSetDebugOption, &setting);
    return noErr;
}

void InstallDebugAssertOutputHandler(DebugAssertOutputHandlerUPP handler) { output = handler; }

void
DebugAssert(OSType signature, UInt32 options, const char *assertion, const char *exception, const char *error, const char *file, long line, void *value)
{
    char text[1024], number[512] = "";
    long code = (long)value;
    if (value && code >= INT_MIN && code <= INT_MAX) {
        const char *called = GetMacOSStatusErrorString((OSStatus)code);
        snprintf(number, sizeof number, *called ? "[%ld = %s] " : "[%ld] ", code, called);
    } else if (value) {
        snprintf(number, sizeof number, "[%p] ", value);
    }
    snprintf(text, sizeof text, "DebugAssert: %s %s%s %s[%s:%ld]", assertion ?: "(null)", number, exception ?: "", error ?: "", file ?: "", line);
    if (output) {
        Str255 message;
        size_t length = strlen(text) < 255 ? strlen(text) : 255;
        message[0] = (UInt8)length;
        memcpy(message + 1, text, length);
        output(signature, options, assertion ?: "", exception ?: "", error ?: "", file ?: "", line, value, message);
    } else {
        os_log_error(OS_LOG_DEFAULT, "%{public}s", text);
        fprintf(stderr, "%s\n", text);
    }
}

/* The constants that headers have for an error, "a / b" if there are several. */
const char *
GetMacOSStatusErrorString(OSStatus error)
{
    static const struct {
        int code;
        const char *name;
    } names[] = {
#include "ErrorNames.inc"
    };
    size_t low = 0, high = sizeof names / sizeof *names;
    while (low < high) {
        size_t middle = (low + high) / 2;
        if (names[middle].code < error)
            low = middle + 1;
        else
            high = middle;
    }
    return low < sizeof names / sizeof *names && names[low].code == error ? names[low].name : "";
}

void SysError(short code) { fprintf(stderr, "SysError(%d) was called!\n", code); }
