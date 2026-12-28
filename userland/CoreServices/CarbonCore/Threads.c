/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The Thread Manager's cooperative threads. Each has a pthread, and one runs
 * at a time: the others wait until it yields, stops or ends.
 *
 * "The application" is the pthread that used the manager first. Turns go round
 * the threads in the order they were made, and then to the application. A
 * thread that was asked for (YieldToThread) takes no turn: the round goes on
 * from where it was. When the thread whose turn it was goes away, the round
 * begins again. An ID is the thread's pthread_t, as on macOS.
 */
#include "CarbonCore_Finch.h"
#include <pthread.h>
#include <sched.h>
#include <unistd.h>

struct thread {
    struct thread *next;
    pthread_t native;
    pthread_cond_t turn;
    ThreadEntryTPP entry;
    void *parameter;
    void **result;
    ThreadState state; /* kReadyThreadState, also for the one that runs, or kStoppedThreadState */
    bool begun, gone;
    ThreadSwitchTPP in, out;
    void *in_parameter, *out_parameter;
    ThreadTerminationTPP terminator;
    void *terminator_parameter;
};

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static struct thread app = {.turn = PTHREAD_COND_INITIALIZER, .begun = true};
static struct thread *threads;        /* in the order they were made, without the application */
static struct thread *running;        /* NULL while the manager wasn't used */
static struct thread *last_in_round;  /* whose turn it was; NULL at the start of a round */
static ThreadSchedulerTPP scheduler;
static unsigned critical;

static ThreadID id_of(const struct thread *thread) { return (ThreadID)thread->native; }

/* The functions down to leave() are called with the lock. */

static void
begin(void)
{
    if (!running) {
        app.native = pthread_self();
        running = &app;
    }
}

static struct thread *
find(ThreadID id)
{
    begin();
    if (id == kCurrentThreadID)
        return running;
    if (id == kApplicationThreadID || id == id_of(&app))
        return &app;
    struct thread *each = threads;
    while (each && id_of(each) != id)
        each = each->next;
    return each;
}

static bool ready(const struct thread *thread) { return thread && thread->state == kReadyThreadState; }

/* Whose turn is next; `yielding`'s only if no other is ready. NULL if all are stopped. */
static struct thread *
next_in_round(struct thread *yielding)
{
    struct thread *start = last_in_round == &app ? NULL : last_in_round, *each;
    for (each = start ? start->next : threads; each; each = each->next)
        if (ready(each) && each != yielding)
            return last_in_round = each;
    if (ready(&app) && &app != yielding)
        return last_in_round = &app;
    for (each = threads; each; each = each->next)
        if (ready(each) && each != yielding)
            return last_in_round = each;
    return ready(yielding) ? yielding : NULL;
}

/* Who runs after `from`, who is NULL if it has ended. */
static struct thread *
choose(struct thread *from, ThreadID suggested)
{
    struct thread *chosen = NULL;
    if (scheduler) {
        ThreadSchedulerTPP call = scheduler;
        struct thread *turn = from ? NULL : next_in_round(NULL);
        SchedulerInfoRec info = {sizeof info, from ? id_of(from) : kNoThreadID, turn ? id_of(turn) : suggested, kNoThreadID};
        pthread_mutex_unlock(&lock);
        ThreadID id = call(&info);
        pthread_mutex_lock(&lock);
        chosen = id == kNoThreadID ? turn : find(id);
    } else if (suggested != kNoThreadID) {
        chosen = find(suggested);
    }
    return ready(chosen) ? chosen : next_in_round(from);
}

static void
call_switcher(struct thread *thread, bool in)
{
    ThreadSwitchTPP call = in ? thread->in : thread->out;
    if (!call)
        return;
    pthread_mutex_unlock(&lock);
    call(id_of(thread), in ? thread->in_parameter : thread->out_parameter);
    pthread_mutex_lock(&lock);
}

static void
hand_over(struct thread *to)
{
    running = to;
    pthread_cond_signal(&to->turn);
}

static void
wait_for_turn(struct thread *thread)
{
    while (running != thread && !thread->gone)
        pthread_cond_wait(&thread->turn, &lock);
    if (thread->gone) { /* disposed of by another, who waits for this pthread */
        pthread_mutex_unlock(&lock);
        pthread_exit(NULL);
    }
    call_switcher(thread, true);
}

/* Let another run, if there's one. */
static OSErr
reschedule(ThreadID suggested)
{
    begin();
    struct thread *self = running;
    if (!pthread_equal(self->native, pthread_self()))
        return noErr; /* a thread that the manager didn't make: there's nobody to wait for */
    struct thread *next = choose(self, suggested);
    if (!next) {
        self->state = kReadyThreadState;
        return threadProtocolErr;
    }
    if (next == self)
        return noErr;
    call_switcher(self, false);
    hand_over(next);
    wait_for_turn(self);
    return noErr;
}

static void
leave(struct thread *thread)
{
    struct thread **link = &threads;
    while (*link && *link != thread)
        link = &(*link)->next;
    if (*link)
        *link = thread->next;
    if (last_in_round == thread)
        last_in_round = NULL;
}

/* The thread that runs is over. It keeps its turn while its terminator is called. */
static void
finish(struct thread *self, void *result)
{
    if (self->result)
        *self->result = result;
    if (self->terminator)
        self->terminator(id_of(self), self->terminator_parameter);
    pthread_mutex_lock(&lock);
    leave(self);
    pthread_detach(self->native);
    struct thread *next = choose(NULL, kNoThreadID);
    if (!next) { /* nobody can go on, so the application does */
        app.state = kReadyThreadState;
        next = &app;
    }
    hand_over(next);
    pthread_mutex_unlock(&lock);
    pthread_cond_destroy(&self->turn);
    free(self);
}

static void *
thread_main(void *context)
{
    struct thread *self = context;
    pthread_mutex_lock(&lock);
    self->begun = true;
    wait_for_turn(self);
    pthread_mutex_unlock(&lock);
    finish(self, self->entry(self->parameter));
    return NULL;
}

OSErr
NewThread(ThreadStyle threadStyle, ThreadEntryTPP threadEntry, void *threadParam, Size stackSize,
          ThreadOptions options, void **threadResult, ThreadID *threadMade)
{
    if (!threadEntry || !threadMade || threadStyle == kPreemptiveThread)
        return paramErr;
    struct thread *made = calloc(1, sizeof *made);
    if (!made)
        return memFullErr;
    pthread_cond_init(&made->turn, NULL);
    made->entry = threadEntry;
    made->parameter = threadParam;
    made->result = threadResult;
    made->state = options & kNewSuspend ? kStoppedThreadState : kReadyThreadState;

    pthread_attr_t attributes;
    pthread_attr_init(&attributes);
    Size size = 0;
    GetDefaultThreadStackSize(kCooperativeThread, &size);
    if (stackSize > size)
        size = (stackSize + vm_page_size - 1) / vm_page_size * vm_page_size;
    pthread_attr_setstacksize(&attributes, (size_t)size);

    pthread_mutex_lock(&lock);
    begin();
    int error = pthread_create(&made->native, &attributes, thread_main, made);
    if (!error) {
        struct thread **end = &threads;
        while (*end)
            end = &(*end)->next;
        *end = made;
        *threadMade = id_of(made);
    }
    pthread_mutex_unlock(&lock);
    pthread_attr_destroy(&attributes);
    if (error) {
        pthread_cond_destroy(&made->turn);
        free(made);
        return memFullErr;
    }
    return noErr;
}

OSErr
DisposeThread(ThreadID threadToDump, void *threadResult, Boolean recycleThread)
{
    (void)recycleThread; /* (no threads are kept) */
    pthread_mutex_lock(&lock);
    struct thread *thread = find(threadToDump);
    bool self = thread && thread == running;
    pthread_mutex_unlock(&lock);
    if (!thread)
        return threadNotFoundErr;
    if (thread == &app)
        return threadProtocolErr;
    if (self) {
        finish(thread, threadResult);
        pthread_exit(NULL);
    }
    if (thread->result)
        *thread->result = threadResult;
    if (thread->terminator)
        thread->terminator(threadToDump, thread->terminator_parameter);
    pthread_mutex_lock(&lock);
    leave(thread);
    thread->gone = true;
    pthread_cond_signal(&thread->turn);
    pthread_mutex_unlock(&lock);
    pthread_join(thread->native, NULL);
    pthread_cond_destroy(&thread->turn);
    free(thread);
    return noErr;
}

OSErr
YieldToThread(ThreadID suggestedThread)
{
    pthread_mutex_lock(&lock);
    OSErr error = critical ? threadProtocolErr : suggestedThread != kNoThreadID && !find(suggestedThread) ? threadNotFoundErr : reschedule(suggestedThread);
    pthread_mutex_unlock(&lock);
    return error;
}

OSErr YieldToAnyThread(void) { return YieldToThread(kNoThreadID); }

#undef GetCurrentThread
OSErr
GetCurrentThread(ThreadID *currentThreadID)
{
    if (!currentThreadID)
        return paramErr;
    pthread_mutex_lock(&lock);
    begin();
    pthread_mutex_unlock(&lock);
    *currentThreadID = (ThreadID)pthread_self();
    return noErr;
}

OSErr
GetThreadState(ThreadID threadToGet, ThreadState *threadState)
{
    if (!threadState)
        return paramErr;
    pthread_mutex_lock(&lock);
    struct thread *thread = find(threadToGet);
    if (thread)
        *threadState = thread == running ? kRunningThreadState : thread->state;
    pthread_mutex_unlock(&lock);
    return thread ? noErr : threadNotFoundErr;
}

OSErr
SetThreadState(ThreadID threadToSet, ThreadState newState, ThreadID suggestedThread)
{
    OSErr error = noErr;
    pthread_mutex_lock(&lock);
    struct thread *thread = find(threadToSet);
    if (!thread) {
        error = threadNotFoundErr;
    } else if (newState == kRunningThreadState) {
        error = thread == running ? noErr : threadProtocolErr;
    } else if (newState != kReadyThreadState && newState != kStoppedThreadState) {
        error = threadProtocolErr;
    } else if (thread != running) {
        thread->state = newState;
    } else if (newState == kStoppedThreadState && critical) {
        error = threadProtocolErr;
    } else if (!critical) {
        thread->state = newState;
        error = reschedule(suggestedThread);
    }
    pthread_mutex_unlock(&lock);
    return error;
}

OSErr
SetThreadStateEndCritical(ThreadID threadToSet, ThreadState newState, ThreadID suggestedThread)
{
    /* (the thread that runs doesn't yield if it's only to be ready, which it is) */
    if (newState != kStoppedThreadState) {
        OSErr error = SetThreadState(threadToSet, newState, suggestedThread), end = ThreadEndCritical();
        return error ? error : end;
    }
    OSErr end = ThreadEndCritical();
    return end ? end : SetThreadState(threadToSet, newState, suggestedThread);
}

/* No thread yields in a critical region. */
OSErr
ThreadBeginCritical(void)
{
    pthread_mutex_lock(&lock);
    critical++;
    pthread_mutex_unlock(&lock);
    return noErr;
}

OSErr
ThreadEndCritical(void)
{
    pthread_mutex_lock(&lock);
    OSErr error = critical ? noErr : threadProtocolErr;
    if (critical)
        critical--;
    pthread_mutex_unlock(&lock);
    return error;
}

OSErr
SetThreadScheduler(ThreadSchedulerTPP threadScheduler)
{
    pthread_mutex_lock(&lock);
    begin();
    scheduler = threadScheduler;
    pthread_mutex_unlock(&lock);
    return noErr;
}

OSErr
SetThreadSwitcher(ThreadID thread, ThreadSwitchTPP threadSwitcher, void *switchProcParam, Boolean inOrOut)
{
    pthread_mutex_lock(&lock);
    struct thread *found = find(thread);
    if (found && inOrOut) {
        found->in = threadSwitcher;
        found->in_parameter = switchProcParam;
    } else if (found) {
        found->out = threadSwitcher;
        found->out_parameter = switchProcParam;
    }
    pthread_mutex_unlock(&lock);
    return found ? noErr : threadNotFoundErr;
}

OSErr
SetThreadTerminator(ThreadID thread, ThreadTerminationTPP terminator, void *terminationProcParam)
{
    pthread_mutex_lock(&lock);
    struct thread *found = find(thread);
    if (found) {
        found->terminator = terminator;
        found->terminator_parameter = terminationProcParam;
    }
    pthread_mutex_unlock(&lock);
    return found ? noErr : threadNotFoundErr;
}

/* macOS refuses these too. */
OSErr
SetDebuggerNotificationProcs(DebuggerNewThreadTPP notifyNewThread, DebuggerDisposeThreadTPP notifyDisposeThread,
                             DebuggerThreadSchedulerTPP notifyThreadScheduler)
{
    (void)notifyNewThread;
    (void)notifyDisposeThread;
    (void)notifyThreadScheduler;
    return paramErr;
}

/* A pool saved the time it took to make a thread; NewThread makes each when it's asked to. */
OSErr
CreateThreadPool(ThreadStyle threadStyle, SInt16 numToCreate, Size stackSize)
{
    (void)numToCreate;
    (void)stackSize;
    return threadStyle == kCooperativeThread ? noErr : paramErr;
}

OSErr
GetThreadCurrentTaskRef(ThreadTaskRef *threadTRef)
{
    if (!threadTRef)
        return paramErr;
    *threadTRef = (ThreadTaskRef)(uintptr_t)getpid();
    return noErr;
}

OSErr
GetThreadStateGivenTaskRef(ThreadTaskRef threadTRef, ThreadID threadToGet, ThreadState *threadState)
{
    if (!threadTRef)
        return paramErr;
    return GetThreadState(threadToGet, threadState);
}

OSErr
SetThreadReadyGivenTaskRef(ThreadTaskRef threadTRef, ThreadID threadToSet)
{
    if (!threadTRef)
        return paramErr;
    pthread_mutex_lock(&lock);
    struct thread *thread = find(threadToSet);
    if (thread)
        thread->state = kReadyThreadState;
    pthread_mutex_unlock(&lock);
    return thread ? noErr : threadNotFoundErr;
}

OSErr
ThreadCurrentStackSpace(ThreadID thread, ByteCount *freeStack)
{
    if (!freeStack)
        return paramErr;
    pthread_mutex_lock(&lock);
    struct thread *found = find(thread);
    pthread_mutex_unlock(&lock);
    if (!found)
        return threadNotFoundErr;
    *freeStack = 0; /* (macOS doesn't say either) */
    return noErr;
}

OSErr
GetDefaultThreadStackSize(ThreadStyle threadStyle, Size *stackSize)
{
    if (!stackSize || (threadStyle != kPreemptiveThread && threadStyle != kCooperativeThread))
        return paramErr;
    *stackSize = threadStyle == kCooperativeThread ? 512 * 1024 : 1024 * 1024;
    return noErr;
}
