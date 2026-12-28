/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Power.h's sleep queue: procedures that hear of the computer's sleep, on the main run loop. */
#include "../CarbonCore/CarbonCore_Finch.h"
#include <IOKit/IOMessage.h>
#include <IOKit/pwr_mgt/IOPMLib.h>
#include <OSServices/Power.h>
#include <dlfcn.h>
#include <pthread.h>

static SleepQRecPtr queue;
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static io_connect_t power;
static IOReturn (*allow)(io_connect_t, intptr_t), (*cancel)(io_connect_t, intptr_t);

static bool
tell(long message)
{
    bool agreed = true;
    pthread_mutex_lock(&lock);
    SleepQRecPtr each = queue;
    pthread_mutex_unlock(&lock);
    while (each) {
        SleepQRecPtr next = each->sleepQLink; /* (it may remove itself) */
        long answer = each->sleepQProc ? each->sleepQProc(message, each) : 0;
        if (message == kSleepRequest && answer)
            agreed = false;
        each = next;
    }
    return agreed;
}

static void
power_changed(void *context, io_service_t service, natural_t message, void *argument)
{
    (void)context, (void)service;
    switch (message) {
    case kIOMessageCanSystemSleep:
        (tell(kSleepRequest) ? allow : cancel)(power, (intptr_t)argument);
        break;
    case kIOMessageSystemWillNotSleep:
        tell(kSleepRevoke);
        break;
    case kIOMessageSystemWillSleep:
        tell(kSleepDemand);
        allow(power, (intptr_t)argument);
        break;
    case kIOMessageSystemHasPoweredOn:
        tell(kSleepWakeUp);
        break;
    }
}

/* IOKit is loaded for the first procedure: most programs have none. */
static void
listen(void *context)
{
    (void)context;
    void *kit = dlopen("/System/Library/Frameworks/IOKit.framework/Versions/A/IOKit", RTLD_LAZY);
    if (!kit)
        return;
    io_connect_t (*add)(void *, IONotificationPortRef *, IOServiceInterestCallback, io_object_t *) = dlsym(kit, "IORegisterForSystemPower");
    CFRunLoopSourceRef (*source)(IONotificationPortRef) = dlsym(kit, "IONotificationPortGetRunLoopSource");
    allow = dlsym(kit, "IOAllowPowerChange");
    cancel = dlsym(kit, "IOCancelPowerChange");
    IONotificationPortRef port = NULL;
    io_object_t notifier;
    if (add && source && allow && cancel && (power = add(NULL, &port, power_changed, &notifier)))
        CFRunLoopAddSource(CFRunLoopGetMain(), source(port), kCFRunLoopCommonModes);
}

void
SleepQInstall(SleepQRecPtr record)
{
    static dispatch_once_t listening;
    if (!record || record->sleepQType != sleepQType)
        return;
    pthread_mutex_lock(&lock);
    SleepQRecPtr *end = &queue;
    while (*end && *end != record)
        end = &(*end)->sleepQLink;
    if (!*end) {
        record->sleepQLink = NULL;
        *end = record;
    }
    pthread_mutex_unlock(&lock);
    dispatch_once_f(&listening, NULL, listen);
}

void
SleepQRemove(SleepQRecPtr record)
{
    pthread_mutex_lock(&lock);
    SleepQRecPtr *at = &queue;
    while (*at && *at != record)
        at = &(*at)->sleepQLink;
    if (*at)
        *at = record->sleepQLink;
    pthread_mutex_unlock(&lock);
}

#undef NewSleepQUPP
#undef DisposeSleepQUPP
#undef InvokeSleepQUPP
SleepQUPP NewSleepQUPP(SleepQProcPtr procedure) { return procedure; }
void DisposeSleepQUPP(SleepQUPP upp) { (void)upp; }
long InvokeSleepQUPP(long message, SleepQRecPtr record, SleepQUPP upp) { return upp(message, record); }
