/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* The Thread Manager: cooperative threads, of which one runs at a time, until it yields. */
#include <CoreServices/CoreServices.h>
#include <dlfcn.h>
#include <stdio.h>
#include <string.h>


static ThreadID made[8];
static int schedules;

static const char *
name(ThreadID id)
{
    static const char *const names[] = {"A", "B", "C", "D", "E", "F", "G", "H"};
    if (id == kApplicationThreadID)
        return "app";
    if (id == kNoThreadID)
        return "none";
    if (id == kCurrentThreadID)
        return "current";
    for (int i = 0; i < 8; i++)
        if (made[i] == id)
            return names[i];
    return "?";
}

static const char *
me(void)
{
    ThreadID id = 0;
    GetCurrentThread(&id);
    return name(id);
}

static void
states(void)
{
    printf("  states");
    for (int i = 0; i < 8; i++) {
        ThreadState state = 99;
        if (made[i]) {
            OSErr error = GetThreadState(made[i], &state);
            printf(" %s:%d/%d", name(made[i]), error, error ? 0 : state);
        }
    }
    puts("");
}

static void *
body(void *parameter)
{
    for (int i = 0; i < 3; i++) {
        printf("  %s step %d (%s)\n", me(), i, (char *)parameter);
        OSErr error = YieldToAnyThread();
        if (error)
            printf("  yield %d\n", error);
    }
    return parameter;
}

static void *
stopper(void *parameter)
{
    printf("  %s stops itself\n", me());
    printf("  %s goes on, %d\n", me(), SetThreadState(kCurrentThreadID, kStoppedThreadState, kNoThreadID));
    return parameter;
}

static void *
jumper(void *parameter)
{
    printf("  %s yields to app\n", me());
    printf("  %s back, %d\n", me(), YieldToThread(kApplicationThreadID));
    return parameter;
}

static void *
disposer(void *parameter)
{
    printf("  %s ends itself\n", me());
    DisposeThread(kCurrentThreadID, "early", false);
    printf("  not here\n");
    return parameter;
}

static void ended(ThreadID id, void *parameter) { printf("  end of %s (%s), current %s\n", name(id), (char *)parameter, me()); }
static void switched(ThreadID id, void *parameter) { printf("  switch %s %s, current %s\n", name(id), (char *)parameter, me()); }

static ThreadID
schedule(SchedulerInfoRecPtr info)
{
    printf("  schedule: size %u, %s, suggested %s, interrupted %s\n", (unsigned)info->InfoRecSize, name(info->CurrentThreadID), name(info->SuggestedThreadID), name(info->InterruptedCoopThreadID));
    if (schedules == 1)
        return made[1];
    if (schedules == 2)
        return kNoThreadID;
    if (schedules == 3)
        return info->CurrentThreadID;
    return info->SuggestedThreadID;
}

static void
yield(int times)
{
    for (int i = 0; i < times; i++) {
        OSErr error = YieldToAnyThread();
        printf("app back %d, %d\n", i, error);
    }
}

int
main(void)
{
    setvbuf(stdout, NULL, _IONBF, 0);
    Dl_info info;
    dladdr((void *)YieldToAnyThread, &info);
    printf("%s\n", info.dli_fname);

    puts("\nthree threads");
    void *results[8] = {0};
    for (int i = 0; i < 3; i++)
        printf("%d ", NewThread(kCooperativeThread, body, "x", 0, kCreateIfNeeded, &results[i], &made[i]));
    puts("");
    states();
    yield(2);
    states();
    yield(3);
    states();
    printf("results %s %s %s\n", (char *)results[0] ?: "-", (char *)results[1] ?: "-", (char *)results[2] ?: "-");

    puts("\nyield to one");
    memset(made, 0, sizeof made);
    for (int i = 0; i < 3; i++)
        NewThread(kCooperativeThread, body, "y", 0, 0, NULL, &made[i]);
    printf("to B %d\n", YieldToThread(made[1]));
    printf("to C %d\n", YieldToThread(made[2]));
    printf("to nobody %d\n", YieldToThread(987654));
    printf("to app %d\n", YieldToThread(kApplicationThreadID));
    states();
    printf("dispose A %d\n", DisposeThread(made[0], "z", false));
    printf("again %d\n", DisposeThread(made[0], "z", false));
    yield(4);
    states();

    puts("\nstopped and started");
    memset(made, 0, sizeof made);
    printf("%d ", NewThread(kCooperativeThread, body, "s", 0, kNewSuspend, NULL, &made[0]));
    printf("%d\n", NewThread(kCooperativeThread, stopper, "t", 0, 0, (void **)&results[1], &made[1]));
    states();
    yield(2);
    states();
    printf("to a stopped one %d\n", YieldToThread(made[0]));
    printf("ready A %d\n", SetThreadState(made[0], kReadyThreadState, kNoThreadID));
    states();
    yield(1);
    printf("stop A %d\n", SetThreadState(made[0], kStoppedThreadState, kNoThreadID));
    yield(1);
    printf("ready B %d\n", SetThreadState(made[1], kReadyThreadState, kNoThreadID));
    yield(1);
    printf("result %s\n", (char *)results[1] ?: "-");
    printf("run A %d\n", SetThreadState(made[0], kRunningThreadState, kNoThreadID));
    states();
    printf("bad state %d, bad thread %d\n", SetThreadState(made[0], 9, kNoThreadID), SetThreadState(987654, kReadyThreadState, kNoThreadID));
    yield(3);

    puts("\nends");
    memset(made, 0, sizeof made);
    NewThread(kCooperativeThread, jumper, "j", 0, 0, NULL, &made[0]);
    NewThread(kCooperativeThread, disposer, "d", 0, 0, (void **)&results[1], &made[1]);
    NewThread(kCooperativeThread, body, "n", 0, 0, (void **)&results[2], &made[2]);
    printf("terminators %d %d %d %d\n", SetThreadTerminator(made[0], ended, "ja"), SetThreadTerminator(made[1], ended, "di"), SetThreadTerminator(made[2], ended, "bo"), SetThreadTerminator(987654, ended, 0));
    printf("dispose C, not begun %d\n", DisposeThread(made[2], "cc", false));
    printf("its result %s\n", (char *)results[2] ?: "-");
    yield(3);
    printf("early result %s\n", (char *)results[1] ?: "-");

    puts("\ncritical");
    memset(made, 0, sizeof made);
    NewThread(kCooperativeThread, body, "c", 0, 0, NULL, &made[0]);
    printf("end without begin %d\n", ThreadEndCritical());
    printf("begin %d %d\n", ThreadBeginCritical(), ThreadBeginCritical());
    yield(1);
    printf("to A %d\n", YieldToThread(made[0]));
    printf("end %d\n", ThreadEndCritical());
    yield(1);
    printf("end critical %d\n", SetThreadStateEndCritical(kCurrentThreadID, kReadyThreadState, kNoThreadID));
    printf("end again %d\n", ThreadEndCritical());
    yield(3);
    states();

    puts("\nswitchers");
    memset(made, 0, sizeof made);
    for (int i = 0; i < 2; i++) {
        NewThread(kCooperativeThread, body, "w", 0, 0, NULL, &made[i]);
        printf("%d %d %d\n", SetThreadSwitcher(made[i], switched, "in", true), SetThreadSwitcher(made[i], switched, "out", false), SetThreadTerminator(made[i], ended, "sw"));
    }
    printf("app %d %d nobody %d\n", SetThreadSwitcher(kApplicationThreadID, switched, "in", true), SetThreadSwitcher(kApplicationThreadID, switched, "out", false), SetThreadSwitcher(987654, switched, "", true));
    yield(5);
    printf("none %d %d\n", SetThreadSwitcher(kCurrentThreadID, NULL, NULL, true), SetThreadSwitcher(kCurrentThreadID, NULL, NULL, false));

    puts("\nscheduler");
    for (schedules = 0; schedules < 4; schedules++) {
        memset(made, 0, sizeof made);
        for (int i = 0; i < 2; i++)
            NewThread(kCooperativeThread, body, "h", 0, 0, NULL, &made[i]);
        printf("scheduler %d: %d\n", schedules, SetThreadScheduler(schedule));
        yield(schedules ? 1 : 5);
        if (!schedules) {
            printf("to app %d\n", YieldToThread(kApplicationThreadID));
        }
        printf("off %d\n", SetThreadScheduler(NULL));
        yield(4);
    }
    printf("debugger %d\n", SetDebuggerNotificationProcs(NULL, NULL, NULL));

    puts("\npool");
    Size size = 0;
    OSErr error = CreateThreadPool(kCooperativeThread, 3, 0);
    printf("create %d, preemptive %d, none %d\n", error, CreateThreadPool(kPreemptiveThread, 1, 0), CreateThreadPool(0, 1, 0));
    error = GetDefaultThreadStackSize(kCooperativeThread, &size);
    printf("stack %d %ld\n", error, size);
    printf("preemptive thread %d, no style %d\n", NewThread(kPreemptiveThread, body, "p", 0, 0, NULL, &made[0]), NewThread(0, body, "p", 0, 0, NULL, &made[0]));
    printf("dispose nobody %d\n", DisposeThread(987654, NULL, false));
    ThreadTaskRef task = NULL;
    printf("task %d\n", GetThreadCurrentTaskRef(&task));
    ThreadState state = 9;
    error = GetThreadStateGivenTaskRef(task, kApplicationThreadID, &state);
    printf("app's state %d %d\n", error, state);
    return 0;
}
