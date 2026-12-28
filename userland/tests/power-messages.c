/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * For instrumentbar-test: the system's power messages, without the system. Loaded into the bar
 * (DYLD_INSERT_LIBRARIES), it answers IORegisterForSystemPower and IOAllowPowerChange itself, so the bar has
 * nothing to do with the computer's own power management and nothing sleeps. SIGUSR2 is the message that
 * the system will sleep; what the bar answers, and whether the screen was locked by then, goes to the
 * file FINCH_TEST_POWER.
 */
#include <IOKit/IOKitLib.h>
#include <IOKit/IOMessage.h>
#include <IOKit/pwr_mgt/IOPMLib.h>
#include <dispatch/dispatch.h>
#include <signal.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "../WindowServer/FinchWSProtocol.h"

bool FWSGetInputState(FWSInputState *st);

enum { kConnection = 0x7e57, kMessage = 0x51ee9 };
static IOServiceInterestCallback answer;
static void *context;

static io_connect_t
fake_register(void *refcon, IONotificationPortRef *port, IOServiceInterestCallback callback, io_object_t *notifier)
{
    answer = callback;
    context = refcon;
    *port = IONotificationPortCreate(kIOMainPortDefault); /* (a port of its own, which nothing sends to) */
    *notifier = 0;
    signal(SIGUSR2, SIG_IGN);
    static dispatch_source_t asked;
    asked = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGUSR2, 0, dispatch_get_main_queue());
    dispatch_source_set_event_handler(asked, ^{ answer(context, 0, kIOMessageSystemWillSleep, (void *)(intptr_t)kMessage); });
    dispatch_resume(asked);
    return kConnection;
}

static IOReturn
fake_allow(io_connect_t connection, intptr_t message)
{
    FWSInputState st;
    bool locked = FWSGetInputState(&st) && (st.flags & FWS_INPUT_LOCKED);
    FILE *f = fopen(getenv("FINCH_TEST_POWER"), "a");
    fprintf(f, "sleep allowed: the right message %d, the screen locked %d\n", connection == kConnection && message == kMessage, locked);
    fclose(f);
    return kIOReturnSuccess;
}

__attribute__((used, section("__DATA,__interpose"))) static const struct {
    const void *new, *old;
} interposed[] = {{(const void *)fake_register, (const void *)IORegisterForSystemPower}, {(const void *)fake_allow, (const void *)IOAllowPowerChange}};
