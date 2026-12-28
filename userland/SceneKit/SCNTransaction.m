/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* SceneKit: transactions. Each thread has its own; without begin there's one that ends with the run loop's turn. */
#import "SCN_Finch.h"
#include <pthread.h>

/* Everything that a transaction waits for holds this; the last one to let go has it completed. */
@interface FSCNEnd : NSObject {
@public
    void (^completion)(void);
}
@end
@implementation FSCNEnd
- (void)dealloc { if (completion) dispatch_async(dispatch_get_main_queue(), completion); }
@end

@interface FSCNFrame : NSObject {
@public
    CFTimeInterval duration;
    CAMediaTimingFunction *timing;
    BOOL disabled;
    void (^completion)(void);
    NSMutableDictionary *values;
    FSCNEnd *end;                               /* if something is animated in it */
}
@end
@implementation FSCNFrame
@end

@interface FSCNThread : NSObject {
@public
    NSMutableArray<FSCNFrame *> *frames;        /* those that begin opened */
    FSCNFrame *implicit;
    NSMutableSet<id<FSCNCommitting>> *changed;
    NSMutableArray<FSCNPlaying *> *moving;      /* changes that begin to move with the commit */
    BOOL waiting;                               /* the run loop has been asked to commit */
    int quiet;                                  /* only what is changed in a transaction deeper than this is animated */
}
@end
@implementation FSCNThread
@end

static pthread_mutex_t gLock = PTHREAD_RECURSIVE_MUTEX_INITIALIZER;

void FSCNLock(void) { pthread_mutex_lock(&gLock); }
void FSCNUnlock(void) { pthread_mutex_unlock(&gLock); }

static FSCNThread *Current(void)
{
    static NSString *const key = @"FinchSceneKitTransactions";
    NSMutableDictionary *thread = NSThread.currentThread.threadDictionary;
    FSCNThread *t = thread[key];
    if (!t) {
        t = [FSCNThread new];
        t->frames = [NSMutableArray new];
        t->changed = [[NSMutableSet alloc] init];
        t->moving = [NSMutableArray new];
        t->quiet = -1;
        thread[key] = t;
    }
    return t;
}

static FSCNFrame *Frame(FSCNThread *t)
{
    if (t->frames.lastObject) return t->frames.lastObject;
    if (!t->implicit) t->implicit = [FSCNFrame new];
    return t->implicit;
}

static void CommitChanges(FSCNThread *t)
{
    FSCNLock();
    while (t->changed.count) {
        NSSet *changed = t->changed;
        t->changed = [[NSMutableSet alloc] init];
        for (id<FSCNCommitting> o in changed) [o _finchCommit];
    }
    if (t->moving.count) {
        FSCNBegin(t->moving);
        [t->moving removeAllObjects];
    }
    FSCNUnlock();
}

void FSCNCommitNow(void) { CommitChanges(Current()); }

static void Finish(FSCNFrame *frame)
{
    if (!frame->end) frame->end = [FSCNEnd new];
    frame->end->completion = frame->completion;
    frame->end = nil;
}

BOOL FSCNOpenTransaction(double *duration, CAMediaTimingFunction *__strong *timing, int *depth)
{
    FSCNThread *t = Current();
    FSCNFrame *frame = Frame(t);
    *depth = (int)t->frames.count;
    if (*depth <= t->quiet || frame->disabled || !(frame->duration > 0)) return NO;
    *duration = frame->duration;
    *timing = frame->timing;
    return YES;
}
id FSCNWaiter(void)
{
    FSCNThread *t = Current();
    if ((int)t->frames.count <= t->quiet) return nil;
    FSCNFrame *frame = Frame(t);
    if (!frame->end) frame->end = [FSCNEnd new];
    return frame->end;
}
void FSCNPend(FSCNPlaying *change)
{
    [Current()->moving addObject:change];
    FSCNTouch(nil);     /* there is something to commit */
}
int FSCNQuiet(int depth)
{
    FSCNThread *t = Current();
    int was = t->quiet;
    t->quiet = depth;
    return was;
}
int FSCNDepth(void) { return (int)Current()->frames.count; }

static void EndImplicit(FSCNThread *t)
{
    FSCNFrame *frame = t->implicit;
    t->implicit = nil;
    CommitChanges(t);
    if (frame) Finish(frame);
}

void FSCNTouch(id<FSCNCommitting> object)
{
    FSCNThread *t = Current();
    if (object) [t->changed addObject:object];
    if (t->waiting) return;
    t->waiting = YES;
    CFRunLoopObserverRef observer = CFRunLoopObserverCreateWithHandler(NULL, kCFRunLoopBeforeWaiting | kCFRunLoopExit, false, 1900000,
        ^(CFRunLoopObserverRef o, CFRunLoopActivity activity) {
            t->waiting = NO;
            if (!t->frames.count) EndImplicit(t);
        });
    CFRunLoopAddObserver(CFRunLoopGetCurrent(), observer, kCFRunLoopCommonModes);
    CFRelease(observer);
}

@implementation SCNTransaction
+ (void)begin
{
    FSCNThread *t = Current();
    FSCNFrame *frame = [FSCNFrame new], *outer = t->frames.lastObject;
    frame->duration = outer ? outer->duration : 0.25;
    frame->timing = outer ? outer->timing : nil;
    frame->disabled = outer ? outer->disabled : NO;
    [t->frames addObject:frame];
}
+ (void)commit
{
    FSCNThread *t = Current();
    FSCNFrame *frame = t->frames.lastObject;
    if (!frame) {
        EndImplicit(t);
        return;
    }
    [t->frames removeLastObject];
    /* what an inner one changed shows when the outermost ends */
    if (!t->frames.count) CommitChanges(t);
    Finish(frame);
}
+ (void)flush { EndImplicit(Current()); }
+ (void)lock { FSCNLock(); }
+ (void)unlock { FSCNUnlock(); }
+ (CFTimeInterval)animationDuration { return Frame(Current())->duration; }
+ (void)setAnimationDuration:(CFTimeInterval)d { Frame(Current())->duration = d; }
+ (CAMediaTimingFunction *)animationTimingFunction { return Frame(Current())->timing; }
+ (void)setAnimationTimingFunction:(CAMediaTimingFunction *)f { Frame(Current())->timing = f; }
+ (BOOL)disableActions { return Frame(Current())->disabled; }
+ (void)setDisableActions:(BOOL)d { Frame(Current())->disabled = d; }
+ (void (^)(void))completionBlock { return Frame(Current())->completion; }
+ (void)setCompletionBlock:(void (^)(void))b { Frame(Current())->completion = [b copy]; }
+ (id)valueForKey:(NSString *)key { return Frame(Current())->values[key]; }
+ (void)setValue:(id)value forKey:(NSString *)key
{
    FSCNFrame *f = Frame(Current());
    if (!f->values) f->values = [NSMutableDictionary new];
    f->values[key] = value;
}
@end
