/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Playing animations. Finch has no render server: the process that owns a layer tree also
 * animates it. A commit (at the end of the outermost transaction, or of the run loop's turn)
 * starts the animations that were added to trees that show, and a 60 Hz timer, running only
 * while something plays, has the views that show them draw again and ends what is over.
 * What is drawn is each layer's presentation at that moment (CALayer.m).
 *
 * Everything shared here is behind one recursive lock; delegates and completion blocks are
 * always called later, from the main queue, outside it.
 */
#import "CAPlay_Finch.h"
#include <pthread.h>

double FinchAnimationTotal(CAAnimation *a);

__attribute__((visibility("default"))) BOOL (*FinchCALayerIsShown)(CALayer *root);

static pthread_mutex_t mutex = PTHREAD_RECURSIVE_MUTEX_INITIALIZER;
void FinchLayerLock(void) { pthread_mutex_lock(&mutex); }
void FinchLayerUnlock(void) { pthread_mutex_unlock(&mutex); }

/* An animation that has begun and isn't over. */
@interface FinchPlaying : NSObject {
@public
    CALayer *layer;
    CAAnimation *animation;
    NSString *key;
    NSArray<FinchCompletion *> *completions;
}
@end
@implementation FinchPlaying
- (void)dealloc
{
    [layer release];
    [animation release];
    [key release];
    [completions release];
    [super dealloc];
}
@end

static NSMutableArray<FinchPlaying *> *waiting, *playing;   /* added, begun */
static NSMutableArray *starts, *stops;                      /* animations whose delegates are to be told; stops are {animation, finished} */
static NSMutableArray<CALayer *> *dirty;
static CFMutableSetRef rendered;                            /* roots a CARenderer shows, unretained */
static CFMutableSetRef offline;                             /* those of them with times of their own */
static NSTimer *ticker;

void
FinchLayerSetRendered(CALayer *root, BOOL flag)
{
    FinchLayerLock();
    if (!rendered) rendered = CFSetCreateMutable(NULL, 0, NULL);
    if (flag) CFSetAddValue(rendered, root);
    else CFSetRemoveValue(rendered, root);
    if (root) FinchLayerNeedsCommit(root);
    FinchLayerUnlock();
}

__attribute__((visibility("default"))) void
FinchCALayerSetOffline(CALayer *root, BOOL flag)
{
    FinchLayerLock();
    if (!offline) offline = CFSetCreateMutable(NULL, 0, NULL);
    if (flag) CFSetAddValue(offline, root);
    else CFSetRemoveValue(offline, root);
    FinchLayerUnlock();
    FinchLayerSetRendered(root, flag);
}

static BOOL
is_offline(CALayer *layer)
{
    if (!offline || !CFSetGetCount(offline)) return NO;
    for (CALayer *up; (up = [layer _finchParent]);) layer = up;
    return CFSetContainsValue(offline, layer);
}

static BOOL
is_shown(CALayer *layer)
{
    CALayer *root = layer;
    for (CALayer *up; (up = [root _finchParent]);) root = up;
    return (rendered && CFSetContainsValue(rendered, root)) || FinchContextHasRoot(root) || (FinchCALayerIsShown && FinchCALayerIsShown(root));
}

static BOOL
is_under(CALayer *layer, CALayer *root)
{
    for (; layer; layer = [layer _finchParent])
        if (layer == root) return YES;
    return NO;
}

#pragma mark Time

CFTimeInterval
FinchLayerTime(CALayer *layer, CFTimeInterval absolute, BOOL committed)
{
    CALayer *up = [layer inheritsTiming] ? [layer _finchParent] : nil;
    CFTimeInterval t = up ? FinchLayerTime(up, absolute, committed) : absolute;
    FinchTiming m = [layer _finchTiming:committed];
    return (t - m.beginTime) * m.speed + m.timeOffset;
}

/* From one layer's time (nil: absolute) to another's, up to the closest layer both are under
   and down again, so a stopped clock above them doesn't matter. */
CFTimeInterval
FinchLayerConvertTime(CFTimeInterval t, CALayer *from, CALayer *to)
{
    CALayer *common = from;
    for (; common && !is_under(to, common); common = [common _finchParent]) {
        FinchTiming m = [common _finchTiming:NO];
        t = (m.speed ? (t - m.timeOffset) / m.speed : 0) + m.beginTime;
    }
    CFMutableArrayRef down = CFArrayCreateMutable(NULL, 0, NULL);
    for (CALayer *l = to; l && l != common; l = [l _finchParent]) CFArrayAppendValue(down, l);
    for (CFIndex i = CFArrayGetCount(down); i-- > 0;) {
        FinchTiming m = [(CALayer *)CFArrayGetValueAtIndex(down, i) _finchTiming:NO];
        t = (t - m.beginTime) * m.speed + m.timeOffset;
    }
    CFRelease(down);
    return t;
}

static BOOL
clock_runs(CALayer *layer)
{
    for (; layer; layer = [layer inheritsTiming] ? [layer _finchParent] : nil)
        if ([layer _finchTiming:YES].speed == 0) return NO;
    return YES;
}

static BOOL
is_over(FinchPlaying *p)
{
    double speed = fabs([p->animation speed]);
    double elapsed = (FinchLayerTime(p->layer, CACurrentMediaTime(), YES) - [p->animation beginTime]) * speed;
    return elapsed >= FinchAnimationTotal(p->animation);
}

#pragma mark Telling

static void
tell(void)
{
    if (![starts count] && ![stops count]) return;
    NSArray *began = [starts copy], *ended = [stops copy];
    [starts removeAllObjects];
    [stops removeAllObjects];
    dispatch_async(dispatch_get_main_queue(), ^{
        for (CAAnimation *a in began) {
            id delegate = [a delegate];
            if ([delegate respondsToSelector:@selector(animationDidStart:)]) [delegate animationDidStart:a];
        }
        for (NSArray *each in ended) {
            CAAnimation *a = each[0];
            id delegate = [a delegate];
            if ([delegate respondsToSelector:@selector(animationDidStop:finished:)]) [delegate animationDidStop:a finished:[each[1] boolValue]];
        }
        [began release];
        [ended release];
    });
}

static void
stop(FinchPlaying *p, BOOL finished)
{
    if ([p->animation delegate]) [stops addObject:@[ p->animation, @(finished) ]];
    for (FinchCompletion *c in p->completions) [c leave];
}

#pragma mark The clock

@interface FinchTicker : NSObject
@end
@implementation FinchTicker
+ (void)tick:(NSTimer *)timer
{
    FinchLayerLock();
    BOOL running = NO;
    for (FinchPlaying *p in [[playing copy] autorelease]) {
        if (!clock_runs(p->layer) || is_offline(p->layer)) continue;
        BOOL shows = YES;
        BOOL over = is_over(p);
        if (over) {
            [playing removeObjectIdenticalTo:p];
            if ([p->animation isRemovedOnCompletion]) [p->layer _finchForget:p->animation key:p->key];
            stop(p, YES);
        } else if (is_shown(p->layer) && !FinchContextIsUnhosted(p->layer)) {
            running = YES;
        } else {   /* (in a window that's put away, or a context nobody shows: endless ones wait until it draws again) */
            shows = NO;
            if (!isinf(FinchAnimationTotal(p->animation))) running = YES;
        }
        if (shows) [p->layer _finchChanged];
    }
    tell();
    if (!running) {
        [ticker invalidate];
        [ticker release];
        ticker = nil;
    }
    FinchLayerUnlock();
}
@end

static void
run_clock(void)
{
    if (ticker || ![playing count]) return;
    ticker = [[NSTimer timerWithTimeInterval:1.0 / 60 target:[FinchTicker class] selector:@selector(tick:) userInfo:nil repeats:YES] retain];
    [[NSRunLoop mainRunLoop] addTimer:ticker forMode:NSRunLoopCommonModes];
}

/* A tree is about to be drawn for a screen: what isn't committed yet is, and the clock runs. */
void
FinchLayerWillDraw(CALayer *root)
{
    FinchLayerLock();
    if (![root _finchCommitted] && is_shown(root)) FinchLayerNeedsCommit(root);
    if (!FinchExplicitTransactionOpen()) FinchCommit();
    run_clock();
    FinchLayerUnlock();
}

BOOL
FinchIsPlaying(CALayer *root)
{
    BOOL yes = NO;
    FinchLayerLock();
    for (FinchPlaying *p in playing)
        if (is_under(p->layer, root) && clock_runs(p->layer)) yes = YES;
    FinchLayerUnlock();
    return yes;
}

#pragma mark Commits

void
FinchCommitWhenIdle(void)
{
    static BOOL installed;
    if (installed) return;
    installed = YES;
    /* (after the run loop's other work, before it waits: Core Animation's place) */
    CFRunLoopObserverRef o = CFRunLoopObserverCreateWithHandler(NULL, kCFRunLoopBeforeWaiting | kCFRunLoopExit, true, 2000000,
        ^(CFRunLoopObserverRef observer, CFRunLoopActivity activity) {
            if (!FinchExplicitTransactionOpen()) FinchCommit();
        });
    CFRunLoopAddObserver(CFRunLoopGetMain(), o, kCFRunLoopCommonModes);
    CFRelease(o);
}

void
FinchLayerNeedsCommit(CALayer *layer)
{
    FinchLayerLock();
    if (!dirty) {
        dirty = [[NSMutableArray alloc] init];
        waiting = [[NSMutableArray alloc] init];
        playing = [[NSMutableArray alloc] init];
        starts = [[NSMutableArray alloc] init];
        stops = [[NSMutableArray alloc] init];
    }
    if ([dirty indexOfObjectIdenticalTo:layer] == NSNotFound) [dirty addObject:layer];
    FinchCommitWhenIdle();
    FinchLayerUnlock();
    /* (a change outside any transaction opens the implicit one) */
    if (pthread_main_np()) FinchEnsureTransaction();
    else CFRunLoopWakeUp(CFRunLoopGetMain());
}

void
FinchAnimationAdded(CALayer *layer, CAAnimation *animation, NSString *key)
{
    FinchLayerLock();
    FinchLayerNeedsCommit(layer);
    FinchPlaying *p = [[[FinchPlaying alloc] init] autorelease];
    p->layer = [layer retain];
    p->animation = [animation retain];
    p->key = [key copy];
    p->completions = [FinchOpenCompletions() retain];
    for (FinchCompletion *c in p->completions) [c enter];
    [waiting addObject:p];
    FinchLayerUnlock();
}

void
FinchAnimationRemoved(CALayer *layer, CAAnimation *animation)
{
    FinchLayerLock();
    for (NSMutableArray *list in waiting ? @[ waiting, playing ] : @[])
        for (FinchPlaying *p in [[list copy] autorelease])
            if (p->animation == animation) {
                [list removeObjectIdenticalTo:p];
                stop(p, NO);
            }
    if (dirty) FinchLayerNeedsCommit(layer);
    FinchLayerUnlock();
}

/* Blocks to run around the next commit: before layout (0), before the layers' changes are taken (1) and after (2);
   between those, 4 comes first, and 3 and 6 after layout. 5 is for when all is over, off the main thread. */
static NSMutableArray *commit_handlers[7];
_Thread_local unsigned FinchCommittingState;

void
FinchAddCommitHandler(void (^block)(void), int phase)
{
    if (phase < 0 || phase > 6 || !block)
        return;
    FinchLayerLock();
    if (!commit_handlers[phase]) commit_handlers[phase] = [[NSMutableArray alloc] init];
    [commit_handlers[phase] addObject:[[block copy] autorelease]];
    FinchLayerUnlock();
    FinchCommitWhenIdle();
    if (pthread_main_np()) FinchEnsureTransaction();
    CFRunLoopWakeUp(CFRunLoopGetMain());
}

static void
run_commit_handlers(int phase)
{
    FinchLayerLock();
    NSArray *blocks = commit_handlers[phase];
    commit_handlers[phase] = nil; /* (one added by a handler is for the next commit) */
    FinchLayerUnlock();
    for (void (^block)(void) in blocks) block();
    [blocks release];
}

static void commit_layers(void);
static void run_clock(void);

void
FinchCommit(void)
{
    unsigned outer = FinchCommittingState;
    FinchCommittingState = FinchTransactionState() | 8;
    run_commit_handlers(4);
    run_commit_handlers(0);
    FinchContextsPrepare();
    run_commit_handlers(3);
    /* (when contexts have something to commit) */
    if (FinchContextsExist()) FinchCommittingState |= 16;
    run_commit_handlers(6);
    run_commit_handlers(1);
    commit_layers();
    /* (no drawing here starts the clock of layers that show elsewhere) */
    if (FinchContextsCommit()) {
        FinchLayerLock();
        run_clock();
        FinchLayerUnlock();
    }
    run_commit_handlers(2);
    FinchCommittingState = outer;
    FinchLayerLock();
    BOOL last = commit_handlers[5] != nil;
    FinchLayerUnlock();
    if (last)
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ run_commit_handlers(5); });
}

static void
commit_layers(void)
{
    FinchLayerLock();
    if (!dirty) {
        FinchLayerUnlock();
        FinchCloseImplicitTransaction();
        return;
    }
    @autoreleasepool {
        /* (a layer given up during the commit goes after it) */
        NSArray<CALayer *> *layers = [[dirty copy] autorelease];
        [dirty removeAllObjects];
        /* (what shows before this commit's changes is what a transition starts from) */
        for (FinchPlaying *p in waiting)
            if ([p->animation isKindOfClass:[CATransition class]] && [p->layer _finchCommitted])
                [p->layer _finchFreezeForTransition:(CATransition *)p->animation];
        for (CALayer *l in layers) {
            BOOL shown = is_shown(l);
            [l _finchCommitValues];
            if (shown != [l _finchCommitted]) [l _finchSetCommitted:shown];
        }
        /* off the trees that show, nothing plays */
        for (FinchPlaying *p in [[playing copy] autorelease])
            if (![p->layer _finchCommitted]) {
                [playing removeObjectIdenticalTo:p];
                [p->layer _finchForget:p->animation key:p->key];
                stop(p, NO);
            }
        CFTimeInterval now = CACurrentMediaTime();
        for (FinchPlaying *p in [[waiting copy] autorelease]) {
            [waiting removeObjectIdenticalTo:p];
            if (![p->layer _finchCommitted] && is_shown(p->layer)) [p->layer _finchSetCommitted:YES];
            if ([p->animation delegate]) [starts addObject:p->animation];
            if (![p->layer _finchCommitted]) {
                [p->layer _finchForget:p->animation key:p->key];
                stop(p, NO);
                continue;
            }
            if ([p->animation beginTime] == 0) [p->animation setBeginTime:FinchLayerTime(p->layer, now, YES)];
            [p->animation _finchSetBegun:YES];
            [playing addObject:p];
            [p->layer _finchChanged];
        }
        tell();
        run_clock();
    }
    FinchLayerUnlock();
    FinchCloseImplicitTransaction();
}

#pragma mark Implicit animations

void
FinchLayerWillChange(CALayer *layer, NSString *key)
{
    if (![layer _finchCommitted]) return;
    FinchLayerNeedsCommit(layer);
    FinchEnsureTransaction();
    if ([CATransaction disableActions]) return;
    id action = [layer actionForKey:key];
    [action runActionForKey:key object:layer arguments:nil];
}
