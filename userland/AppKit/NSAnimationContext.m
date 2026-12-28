/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Animation: NSAnimationContext, the animator proxies of views, windows and
 * constraints (NSAnimatablePropertyContainer), and NSAnimation and
 * NSViewAnimation.
 *
 * An animator steps its target's values on a timer, or sets them and shows the
 * way there (see FinchStep), as Apple's does. A group is a transaction, whose
 * completion handler waits for what it started. NSAnimation runs on a timer, or in a loop when
 * blocking, with Apple's curves, progress marks and delegate calls.
 */
#import "NSView_Finch.h"
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>

#pragma mark NSAnimationContext

@implementation NSAnimationContext {
    NSTimeInterval _duration;
    CAMediaTimingFunction *_timing;
    void (^_completion)(void);
    BOOL _implicit;
    NSMutableArray *_ending;   /* a group's handler, for its transaction to run */
}

static NSString *const kStack = @"FinchAnimationContextStack";

static NSMutableArray<NSAnimationContext *> *
stack(void)
{
    NSMutableDictionary *td = [[NSThread currentThread] threadDictionary];
    NSMutableArray *s = td[kStack];
    if (!s) {
        s = [NSMutableArray array];
        NSAnimationContext *base = [[NSAnimationContext alloc] init];
        [s addObject:base];
        [base release];
        td[kStack] = s;
    }
    return s;
}

- (instancetype)init
{
    self = [super init];
    if (self)
        _duration = 0.25;
    return self;
}

- (void)dealloc
{
    [_timing release];
    [_completion release];
    [_ending release];
    [super dealloc];
}

/* Outside any group, the thread's base context (the same object each time, as Apple's). */
+ (NSAnimationContext *)currentContext { return [stack() firstObject]; }

+ (void)beginGrouping
{
    NSAnimationContext *outer = [self currentContext];
    NSAnimationContext *c = [[NSAnimationContext alloc] init];
    c->_duration = outer->_duration;
    c->_timing = [outer->_timing retain];
    c->_implicit = outer->_implicit;
    c->_completion = [outer->_completion copy];
    [outer setCompletionHandler:nil];
    [stack() addObject:c];
    [c release];
    /* a transaction to match: its animations take the group's timing, and end before the handler */
    NSMutableArray *ending = c->_ending = [[NSMutableArray alloc] init];
    [CATransaction begin];
    [CATransaction setCompletionBlock:^{
        if ([ending count])
            ((void (^)(void))ending[0])();
    }];
    [CATransaction setAnimationDuration:outer->_duration];
    if (outer->_timing)
        [CATransaction setAnimationTimingFunction:outer->_timing];
}

+ (void)endGrouping
{
    NSMutableArray *s = stack();
    if ([s count] < 2)
        return;
    NSAnimationContext *saved = [[[s lastObject] retain] autorelease];
    NSAnimationContext *current = [self currentContext];
    if (current->_completion)
        [saved->_ending addObject:current->_completion];
    [CATransaction commit];
    current->_duration = saved->_duration;
    [current->_timing autorelease];
    current->_timing = [saved->_timing retain];
    [current setAllowsImplicitAnimation:saved->_implicit];
    [current setCompletionHandler:saved->_completion];
    [s removeLastObject];
}

+ (void)runAnimationGroup:(void (NS_NOESCAPE ^)(NSAnimationContext *))changes completionHandler:(void (^)(void))completionHandler
{
    [self beginGrouping];
    NSAnimationContext *c = [self currentContext];
    if (completionHandler)
        [c setCompletionHandler:completionHandler];
    @try {
        if (changes)
            changes(c);
    } @finally {
        [self endGrouping];
    }
}

+ (void)runAnimationGroup:(void (NS_NOESCAPE ^)(NSAnimationContext *))changes
{
    [self runAnimationGroup:changes completionHandler:nil];
}

- (NSTimeInterval)duration { return _duration; }
- (void)setDuration:(NSTimeInterval)d
{
    _duration = d;
    if ([stack() count] > 1)
        [CATransaction setAnimationDuration:d];
}
- (CAMediaTimingFunction *)timingFunction { return _timing; }
- (void)setTimingFunction:(CAMediaTimingFunction *)f
{
    [_timing autorelease];
    _timing = [f retain];
    if ([stack() count] > 1)
        [CATransaction setAnimationTimingFunction:f];
}
- (void (^)(void))completionHandler { return _completion; }
- (void)setCompletionHandler:(void (^)(void))h { [_completion autorelease]; _completion = [h copy]; }
- (BOOL)allowsImplicitAnimation { return _implicit; }
- (void)setAllowsImplicitAnimation:(BOOL)f { _implicit = f; }

@end

#pragma mark The animator proxy

/* A property on its way, by a timer. Windows, constraints, views' bounds, and views that aren't
   set up yet take each value on the way, and setting them directly ends that. A view that is
   set up has its new frame, alpha or hiding at once, and only shows the way there. As Apple's. */
@interface FinchStep : NSObject {
@public
    id target;
    NSString *key;
    id from, to, last;   /* (to and last: nil when only shown) */
    BOOL shown;
    CAAnimation *animation;
    CFTimeInterval began;
    id waiting;   /* holds the group's handler back */
}
@end
@implementation FinchStep
- (void)dealloc
{
    [target release];
    [key release];
    [from release];
    [to release];
    [last release];
    [animation release];
    [waiting release];
    [super dealloc];
}
@end

@interface CATransactionCompletionItem : NSObject
+ (instancetype)completionItem;
- (void)invalidate;
@end
extern id FinchAnimationValue(CAAnimation *animation, CFTimeInterval elapsed, id from, id to, BOOL *over) __attribute__((weak_import));

static NSMutableArray<FinchStep *> *steps;
static NSTimer *stepper;

static id
value_of(id target, NSString *key)
{
    if ([key isEqualToString:@"frame"]) return [NSValue valueWithRect:[(NSView *)target frame]];
    if ([key isEqualToString:@"frameOrigin"]) return [NSValue valueWithPoint:[(NSView *)target frame].origin];
    if ([key isEqualToString:@"frameSize"]) return [NSValue valueWithSize:[(NSView *)target frame].size];
    if ([key isEqualToString:@"bounds"]) return [NSValue valueWithRect:[(NSView *)target bounds]];
    if ([key isEqualToString:@"boundsOrigin"]) return [NSValue valueWithPoint:[(NSView *)target bounds].origin];
    if ([key isEqualToString:@"boundsSize"]) return [NSValue valueWithSize:[(NSView *)target bounds].size];
    return [target valueForKey:key];
}

static void
set_value(id target, NSString *key, id v)
{
    if ([key isEqualToString:@"frame"]) [(NSWindow *)target setFrame:[v rectValue] display:YES];
    else if ([key isEqualToString:@"frameOrigin"]) [(NSView *)target setFrameOrigin:[v pointValue]];
    else if ([key isEqualToString:@"frameSize"]) [(NSView *)target setFrameSize:[v sizeValue]];
    else if ([key isEqualToString:@"bounds"]) [(NSView *)target setBounds:[v rectValue]];
    else if ([key isEqualToString:@"boundsOrigin"]) [(NSView *)target setBoundsOrigin:[v pointValue]];
    else if ([key isEqualToString:@"boundsSize"]) [(NSView *)target setBoundsSize:[v sizeValue]];
    else [target setValue:v forKey:key];
}

static void
end_step(FinchStep *s)
{
    if (s->shown) FinchViewSetShown(s->target, s->key, nil);
    [s->waiting invalidate];   /* (now: the step itself may stay in an autorelease pool) */
    [steps removeObjectIdenticalTo:s];
}

@interface FinchStepper : NSObject
@end
@implementation FinchStepper
+ (void)step:(NSTimer *)timer
{
    for (FinchStep *s in [[steps copy] autorelease]) {
        if ([steps indexOfObjectIdenticalTo:s] == NSNotFound) continue;
        if (s->shown) {
            BOOL over = NO;
            BOOL hiding = [s->key isEqualToString:@"hidden"];
            id to = hiding ? @([(NSView *)s->target isHidden] ? 0.0 : 1.0) : value_of(s->target, s->key);
            id v = FinchAnimationValue(s->animation, CACurrentMediaTime() - s->began, s->from, to, &over);
            if (over || ![(NSView *)s->target window]) end_step(s);
            else FinchViewSetShown(s->target, s->key, v ?: to);
            continue;
        }
        if (![value_of(s->target, s->key) isEqual:s->last]) {   /* (set directly since) */
            end_step(s);
            continue;
        }
        BOOL over = NO;
        id v = FinchAnimationValue(s->animation, CACurrentMediaTime() - s->began, s->from, s->to, &over);
        set_value(s->target, s->key, over || !v ? s->to : v);
        [s->last release];
        s->last = [value_of(s->target, s->key) retain];
        if (over) end_step(s);
    }
    if (![steps count]) {
        [stepper invalidate];
        [stepper release];
        stepper = nil;
    }
}
@end

static FinchStep *
step_of(id target, NSString *key)
{
    for (FinchStep *s in steps)
        if (s->target == target && [s->key isEqualToString:key]) return s;
    return nil;
}

static void
start_step(id target, NSString *key, id from, id to, CAAnimation *animation, BOOL shown)
{
    FinchStep *s = [[[FinchStep alloc] init] autorelease];
    s->target = [target retain];
    s->key = [key copy];
    s->from = [from retain];
    s->to = [to retain];
    s->last = shown ? nil : [from retain];
    s->shown = shown;
    s->animation = [animation copy];
    /* (one with its own duration keeps its own timing, which is linear if it has none) */
    if (![s->animation duration]) {
        [s->animation setDuration:[[NSAnimationContext currentContext] duration]];
        if (![s->animation timingFunction])
            [s->animation setTimingFunction:[[NSAnimationContext currentContext] timingFunction] ?: [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionDefault]];
    }
    s->began = CACurrentMediaTime();
    s->waiting = [[NSClassFromString(@"CATransactionCompletionItem") completionItem] retain];
    if (shown) FinchViewSetShown(target, key, from);
    if (!steps) steps = [[NSMutableArray alloc] init];
    [steps addObject:s];
    if (!stepper) {
        stepper = [[NSTimer timerWithTimeInterval:1.0 / 60 target:[FinchStepper class] selector:@selector(step:) userInfo:nil repeats:YES] retain];
        [[NSRunLoop mainRunLoop] addTimer:stepper forMode:NSRunLoopCommonModes];
    }
}

static BOOL
can_animate(id animation)
{
    return [NSThread isMainThread] && FinchAnimationValue && [[NSAnimationContext currentContext] duration] > 0 &&
           [animation isKindOfClass:[CAPropertyAnimation class]];
}

/* Takes a property to a value through its animation, or sets it at once if it has none. */
static void
animate(id target, NSString *key, id to)
{
    FinchStep *old = step_of(target, key);
    if (old) end_step(old);
    id from = value_of(target, key), animation = [target animationForKey:key];
    if (!animation && [key isEqualToString:@"frame"]) animation = [CABasicAnimation animation];   /* (a window's) */
    if (!can_animate(animation) || [from isEqual:to] || ([target isKindOfClass:[NSView class]] && ![target window]))
        set_value(target, key, to);
    else
        start_step(target, key, from, to, animation, NO);
}

/* What a view and, when its size may change, the views in it show now. */
static void
note_shown(NSView *view, BOOL deep, NSMutableArray *into)
{
    NSNumber *alpha = FinchViewShown(view, @"alphaValue"), *fade = FinchViewShown(view, @"hidden");
    [into addObject:@[ view, FinchViewShown(view, @"frameOrigin") ?: value_of(view, @"frameOrigin"),
                       FinchViewShown(view, @"frameSize") ?: value_of(view, @"frameSize"),
                       alpha ?: @([view alphaValue]), fade ?: @([view isHidden] ? 0.0 : 1.0),
                       value_of(view, @"frameOrigin"), value_of(view, @"frameSize"), @([view alphaValue]), @([view isHidden] ? 0.0 : 1.0) ]];
    if (deep)
        for (NSView *sub in [view subviews]) note_shown(sub, YES, into);
}

/* Changes a view that is set up at once, and shows the way from what it showed. */
static void
animate_shown(NSView *view, BOOL deep, void (^change)(void))
{
    if (![[view window] isVisible] || [[view superview] isHiddenOrHasHiddenAncestor]) {   /* nobody would see it */
        change();
        return;
    }
    NSMutableArray *before = [NSMutableArray array];
    note_shown(view, deep, before);
    change();
    NSArray *keys = @[ @"frameOrigin", @"frameSize", @"alphaValue", @"hidden" ];
    for (NSArray *was in before) {
        NSView *v = was[0];
        id now[] = { value_of(v, @"frameOrigin"), value_of(v, @"frameSize"), @([v alphaValue]), @([v isHidden] ? 0.0 : 1.0) };
        for (int i = 0; i < 4; i++) {
            if ([now[i] isEqual:was[5 + i]]) continue;
            FinchStep *old = step_of(v, keys[i]);
            if (old) end_step(old);
            id animation = i == 3 ? [CABasicAnimation animation] : [v animationForKey:keys[i]];
            if (can_animate(animation)) start_step(v, keys[i], was[1 + i], nil, animation, YES);
        }
    }
}

/* Where a property is going, or where it is. */
static id
destination(id target, NSString *key)
{
    FinchStep *s = step_of(target, key);
    return s && !s->shown ? s->to : value_of(target, key);
}

/*
 * Forwards to its target, but for the setters of animatable properties, which animate, and
 * their getters, which answer where they are going; it answers -class and kind-of as the
 * target does (Apple's is a proxy of a class named after the target's).
 */
@interface FinchAnimator : NSProxy {
@public
    __weak id _target;  /* The target keeps its animator. */
}
@end

@implementation FinchAnimator

- (NSMethodSignature *)methodSignatureForSelector:(SEL)sel { return [_target methodSignatureForSelector:sel]; }
- (void)forwardInvocation:(NSInvocation *)inv
{
    id target = _target;
    SEL sel = [inv selector];
    BOOL window = [target isKindOfClass:[NSWindow class]], view = [target isKindOfClass:[NSView class]];
    double d[4] = {0};
    BOOL size = sel == @selector(setFrame:) || sel == @selector(setFrameSize:);
    if (view && (size || sel == @selector(setFrameOrigin:) || sel == @selector(setAlphaValue:) || sel == @selector(setHidden:)) &&
        FinchViewIsSetUp(target)) {
        animate_shown(target, size, ^{ [inv invokeWithTarget:target]; });
    } else if (view && sel == @selector(setFrame:)) {
        [inv getArgument:d atIndex:2];
        animate(target, @"frameOrigin", [NSValue valueWithPoint:NSMakePoint(d[0], d[1])]);
        animate(target, @"frameSize", [NSValue valueWithSize:NSMakeSize(d[2], d[3])]);
    } else if (window && (sel == @selector(setFrame:display:) || sel == @selector(setFrame:display:animate:))) {
        [inv getArgument:d atIndex:2];
        animate(target, @"frame", [NSValue valueWithRect:NSMakeRect(d[0], d[1], d[2], d[3])]);
    } else if (view && sel == @selector(setBounds:)) {
        [inv getArgument:d atIndex:2];
        animate(target, @"bounds", [NSValue valueWithRect:NSMakeRect(d[0], d[1], d[2], d[3])]);
    } else if (view && (sel == @selector(setFrameOrigin:) || sel == @selector(setBoundsOrigin:))) {
        [inv getArgument:d atIndex:2];
        animate(target, sel == @selector(setFrameOrigin:) ? @"frameOrigin" : @"boundsOrigin", [NSValue valueWithPoint:NSMakePoint(d[0], d[1])]);
    } else if (view && (sel == @selector(setFrameSize:) || sel == @selector(setBoundsSize:))) {
        [inv getArgument:d atIndex:2];
        animate(target, sel == @selector(setFrameSize:) ? @"frameSize" : @"boundsSize", [NSValue valueWithSize:NSMakeSize(d[0], d[1])]);
    } else if (view && (sel == @selector(replaceSubview:with:) || sel == @selector(removeFromSuperview))) {
        /* a transition of the view whose subviews change, if it has one for them (none does by itself) */
        NSView *changes = sel == @selector(removeFromSuperview) ? [target superview] : target;
        id animation = [changes animationForKey:@"subviews"];
        if ([animation isKindOfClass:[CATransition class]] && [[NSAnimationContext currentContext] duration] > 0 && FinchViewIsSetUp(changes) &&
            FinchViewNeedsLayer(changes)) {
            CATransition *t = [[animation copy] autorelease];
            if (![t duration])
                [t setDuration:[[NSAnimationContext currentContext] duration]];
            [[changes layer] addAnimation:t forKey:kCATransition];
        }
        [inv invokeWithTarget:target];
    } else if (window && sel == @selector(setContentView:)) {
        /* as Apple's: nothing between two views can be shown, so one with an animation is there once it is over */
        id animation = [target animationForKey:@"contentView"];
        double takes = [animation isKindOfClass:[CAAnimation class]] ? [(CAAnimation *)animation duration] ?: [[NSAnimationContext currentContext] duration] : 0;
        __unsafe_unretained NSView *content = nil;
        [inv getArgument:&content atIndex:2];
        if (takes > 0 && [[NSAnimationContext currentContext] duration] > 0)
            [target performSelector:@selector(setContentView:) withObject:content afterDelay:takes inModes:@[ NSRunLoopCommonModes ]];
        else
            [target setContentView:content];
    } else if (window && sel == @selector(setAlphaValue:)) {
        [inv getArgument:d atIndex:2];
        animate(target, @"alphaValue", @(d[0]));
    } else if (sel == @selector(setConstant:)) {
        [inv getArgument:d atIndex:2];
        animate(target, @"constant", @(d[0]));
    } else if (view && sel == @selector(frame)) {
        NSRect r = {[destination(target, @"frameOrigin") pointValue], [destination(target, @"frameSize") sizeValue]};
        [inv setReturnValue:&r];
    } else if (sel == @selector(frame) || (view && sel == @selector(bounds))) {
        NSRect r = [destination(target, NSStringFromSelector(sel)) rectValue];
        [inv setReturnValue:&r];
    } else if (sel == @selector(constant) || (window && sel == @selector(alphaValue))) {
        CGFloat v = [destination(target, NSStringFromSelector(sel)) doubleValue];
        [inv setReturnValue:&v];
    } else {
        [inv invokeWithTarget:target];
    }
}

- (id)forwardingTargetForSelector:(SEL)sel
{
    static const char *const ours[] = {"setFrame:", "setFrame:display:", "setFrame:display:animate:", "setBounds:", "setFrameOrigin:", "setFrameSize:",
        "setBoundsOrigin:", "setBoundsSize:", "setAlphaValue:", "setHidden:", "replaceSubview:with:", "removeFromSuperview", "setContentView:", "setConstant:", "frame", "bounds", "constant", "alphaValue"};
    for (size_t i = 0; i < sizeof ours / sizeof *ours; i++)
        if (!strcmp(sel_getName(sel), ours[i])) return nil;   /* (to -forwardInvocation:) */
    return _target;
}
- (BOOL)respondsToSelector:(SEL)sel { return [_target respondsToSelector:sel]; }
- (BOOL)isKindOfClass:(Class)c { return [_target isKindOfClass:c]; }
- (BOOL)isMemberOfClass:(Class)c { return [_target isMemberOfClass:c]; }
- (BOOL)conformsToProtocol:(Protocol *)p { return [_target conformsToProtocol:p]; }
- (Class)class { return [_target class]; }
- (NSString *)description { return [_target description]; }
- (id)animator { return self; }

@end

/* The animator of an object, kept with it (the same proxy each time, as Apple's). */
static id
animator_of(id target)
{
    static const void *key = &key;
    FinchAnimator *a = objc_getAssociatedObject(target, key);
    if (!a) {
        a = [FinchAnimator alloc];
        a->_target = target;
        objc_setAssociatedObject(target, key, a, OBJC_ASSOCIATION_RETAIN);
        [a release];
    }
    return a;
}

static const void *kAnimations = &kAnimations;

static id
default_animation(NSString *key)
{
    static NSSet *keys;
    if (!keys)
        keys = [[NSSet alloc] initWithObjects:@"frame", @"frameOrigin", @"frameSize", @"bounds", @"boundsOrigin",
                                              @"boundsSize", @"alphaValue", @"frameRotation", @"frameCenterRotation",
                                              @"boundsRotation", @"backgroundFilters", @"contentFilters",
                                              @"compositingFilter", @"shadow", @"constant", nil];
    if (![keys containsObject:key])
        return nil;
    static CABasicAnimation *basic;
    if (!basic)
        basic = [[CABasicAnimation animation] retain];
    return basic;
}

#define ANIMATABLE_CONTAINER                                                                                 \
    -(instancetype)animator { return animator_of(self); }                                                   \
    -(NSDictionary<NSAnimatablePropertyKey, id> *)animations                                                \
    {                                                                                                        \
        return objc_getAssociatedObject(self, kAnimations) ?: @{};                                           \
    }                                                                                                        \
    -(void)setAnimations:(NSDictionary<NSAnimatablePropertyKey, id> *)a                                     \
    {                                                                                                        \
        objc_setAssociatedObject(self, kAnimations, [[a copy] autorelease], OBJC_ASSOCIATION_RETAIN);        \
    }                                                                                                        \
    -(id)animationForKey:(NSAnimatablePropertyKey)key                                                       \
    {                                                                                                        \
        id a = [objc_getAssociatedObject(self, kAnimations) objectForKey:key];                              \
        return a ?: [[self class] defaultAnimationForKey:key];                                               \
    }                                                                                                        \
    +(id)defaultAnimationForKey:(NSAnimatablePropertyKey)key { return default_animation(key); }

@implementation NSView (NSAnimatablePropertyContainer)
ANIMATABLE_CONTAINER
@end

@implementation NSWindow (NSAnimatablePropertyContainer)
ANIMATABLE_CONTAINER
@end

@implementation NSLayoutConstraint (NSAnimatablePropertyContainer)
ANIMATABLE_CONTAINER
@end

@implementation NSWindow (FinchAnimationResize)
/* As Apple's: the default resize time, 0.2 s per 150 points the frame's corner moves. */
- (NSTimeInterval)animationResizeTime:(NSRect)newFrame
{
    NSRect f = [self frame];
    CGFloat dx = fabs(NSWidth(newFrame) - NSWidth(f)), dy = fabs(NSHeight(newFrame) - NSHeight(f));
    return sqrt(dx * dx + dy * dy) / 150 * 0.2;
}
@end

#pragma mark NSAnimation

NSAnimationProgress
FinchAnimationCurveValue(NSAnimationCurve curve, NSAnimationProgress t)
{
    switch (curve) {
    case NSAnimationEaseInOut: return (float)((1 - cos(t * M_PI)) / 2);
    case NSAnimationEaseIn: return (float)(1 - cos(t * M_PI_2));
    case NSAnimationEaseOut: return (float)sin(t * M_PI_2);
    default: return t;
    }
}

NSNotificationName NSAnimationProgressMarkNotification = @"NSAnimationProgressMarkNotification";
NSString *NSAnimationProgressMark = @"NSAnimationProgressMark";
NSAnimatablePropertyKey NSAnimationTriggerOrderIn = @"NSAnimationTriggerOrderIn";
NSAnimatablePropertyKey NSAnimationTriggerOrderOut = @"NSAnimationTriggerOrderOut";

@implementation NSAnimation {
    NSTimeInterval _duration;
    NSAnimationCurve _curve;
    NSAnimationBlockingMode _blocking;
    float _frameRate;
    NSAnimationProgress _progress;
    NSArray<NSNumber *> *_marks;
    NSUInteger _nextMark;
    id<NSAnimationDelegate> _delegate;
    NSTimer *_timer;
    NSDate *_start;
    NSArray *_modes;
    BOOL _animating;
}

- (instancetype)initWithDuration:(NSTimeInterval)duration animationCurve:(NSAnimationCurve)curve
{
    self = [super init];
    if (self) {
        _duration = duration;
        _curve = curve;
        _marks = [[NSArray alloc] init];
    }
    return self;
}

- (instancetype)init { return [self initWithDuration:0 animationCurve:NSAnimationEaseInOut]; }

- (instancetype)initWithCoder:(NSCoder *)coder { return [self init]; }
- (void)encodeWithCoder:(NSCoder *)coder {}
- (id)copyWithZone:(NSZone *)zone
{
    NSAnimation *a = [[[self class] allocWithZone:zone] initWithDuration:_duration animationCurve:_curve];
    a->_blocking = _blocking;
    a->_frameRate = _frameRate;
    [a setProgressMarks:_marks];
    return a;
}

- (void)dealloc
{
    [_timer invalidate];
    [_marks release];
    [_start release];
    [_modes release];
    [super dealloc];
}

- (NSTimeInterval)duration { return _duration; }
- (void)setDuration:(NSTimeInterval)d
{
    if (d < 0)
        [NSException raise:NSInvalidArgumentException format:@"%@: duration must be 0 or more", self];
    _duration = d;
}
- (NSAnimationCurve)animationCurve { return _curve; }
- (void)setAnimationCurve:(NSAnimationCurve)c { _curve = c; }
- (NSAnimationBlockingMode)animationBlockingMode { return _blocking; }
- (void)setAnimationBlockingMode:(NSAnimationBlockingMode)m { _blocking = m; }
- (float)frameRate { return _frameRate; }
- (void)setFrameRate:(float)r { _frameRate = MAX(r, 0); }
- (id<NSAnimationDelegate>)delegate { return _delegate; }
- (void)setDelegate:(id<NSAnimationDelegate>)d { _delegate = d; }
- (NSArray<NSRunLoopMode> *)runLoopModesForAnimating { return _modes; }
- (BOOL)isAnimating { return _animating; }
- (NSAnimationProgress)currentProgress { return _progress; }

- (float)currentValue
{
    if ([(id)_delegate respondsToSelector:@selector(animation:valueForProgress:)])
        return [_delegate animation:self valueForProgress:_progress];
    return FinchAnimationCurveValue(_curve, _progress);
}

- (NSArray<NSNumber *> *)progressMarks { return _marks; }
- (void)setProgressMarks:(NSArray<NSNumber *> *)marks
{
    [_marks autorelease];
    _marks = [[marks sortedArrayUsingSelector:@selector(compare:)] copy] ?: [[NSArray alloc] init];
}
- (void)addProgressMark:(NSAnimationProgress)p { [self setProgressMarks:[_marks arrayByAddingObject:@(p)]]; }
- (void)removeProgressMark:(NSAnimationProgress)p
{
    NSMutableArray *m = [[_marks mutableCopy] autorelease];
    [m removeObject:@(p)];
    [self setProgressMarks:m];
}

/* Marks passed on the way to p, then p; ends at 1. */
- (void)setCurrentProgress:(NSAnimationProgress)p
{
    p = MIN(MAX(p, 0), 1);
    _progress = p;
    while (_nextMark < [_marks count] && [_marks[_nextMark] floatValue] <= p) {
        float mark = [_marks[_nextMark++] floatValue];
        if ([(id)_delegate respondsToSelector:@selector(animation:didReachProgressMark:)])
            [_delegate animation:self didReachProgressMark:mark];
        [[NSNotificationCenter defaultCenter] postNotificationName:NSAnimationProgressMarkNotification
                                                            object:self
                                                          userInfo:@{NSAnimationProgressMark : @(mark)}];
    }
}

- (void)_finchTick
{
    NSTimeInterval t = -[_start timeIntervalSinceNow];
    [self setCurrentProgress:_duration > 0 ? (float)(t / _duration) : 1];
    if (_progress >= 1)
        [self _finchFinish:YES];
}

- (void)_finchFinish:(BOOL)ended
{
    [_timer invalidate];
    _timer = nil;
    _animating = NO;
    if (ended && [(id)_delegate respondsToSelector:@selector(animationDidEnd:)])
        [_delegate animationDidEnd:self];
    else if (!ended && [(id)_delegate respondsToSelector:@selector(animationDidStop:)])
        [_delegate animationDidStop:self];
}

- (void)startAnimation
{
    if (_animating)
        return;
    if ([(id)_delegate respondsToSelector:@selector(animationShouldStart:)] && ![_delegate animationShouldStart:self])
        return;
    _animating = YES;
    _nextMark = 0;
    while (_nextMark < [_marks count] && [_marks[_nextMark] floatValue] < _progress)
        _nextMark++;
    [_start release];
    _start = [[NSDate dateWithTimeIntervalSinceNow:-_progress * _duration] retain];
    NSTimeInterval interval = _frameRate > 0 ? 1.0 / _frameRate : 1.0 / 60;
    if (_blocking == NSAnimationBlocking) {
        while (_animating) {
            [self _finchTick];
            if (_animating)
                [NSThread sleepForTimeInterval:interval];
        }
        return;
    }
    _timer = [NSTimer timerWithTimeInterval:interval target:self selector:@selector(_finchTick) userInfo:nil repeats:YES];
    for (NSRunLoopMode mode in _modes ?: @[ NSDefaultRunLoopMode, NSModalPanelRunLoopMode, NSEventTrackingRunLoopMode ])
        [[NSRunLoop currentRunLoop] addTimer:_timer forMode:mode];
}

- (void)stopAnimation
{
    if (_animating)
        [self _finchFinish:NO];
}

- (void)startWhenAnimation:(NSAnimation *)a reachesProgress:(NSAnimationProgress)p {}
- (void)stopWhenAnimation:(NSAnimation *)a reachesProgress:(NSAnimationProgress)p {}
- (void)clearStartAnimation {}
- (void)clearStopAnimation {}

@end

#pragma mark NSViewAnimation

NSViewAnimationKey NSViewAnimationTargetKey = @"NSViewAnimationTargetKey";
NSViewAnimationKey NSViewAnimationStartFrameKey = @"NSViewAnimationStartFrameKey";
NSViewAnimationKey NSViewAnimationEndFrameKey = @"NSViewAnimationEndFrameKey";
NSViewAnimationKey NSViewAnimationEffectKey = @"NSViewAnimationEffectKey";
NSViewAnimationEffectName NSViewAnimationFadeInEffect = @"NSViewAnimationFadeInEffect";
NSViewAnimationEffectName NSViewAnimationFadeOutEffect = @"NSViewAnimationFadeOutEffect";

@implementation NSViewAnimation {
    NSArray *_animations;
    NSMutableArray *_starts;
}

/* As Apple's: half a second, not blocking, ease in and out. */
- (instancetype)initWithViewAnimations:(NSArray<NSDictionary<NSViewAnimationKey, id> *> *)a
{
    self = [super initWithDuration:0.5 animationCurve:NSAnimationEaseInOut];
    if (self) {
        [self setAnimationBlockingMode:NSAnimationNonblocking];
        _animations = [a copy];
    }
    return self;
}

- (void)dealloc
{
    [_animations release];
    [_starts release];
    [super dealloc];
}

- (NSArray *)viewAnimations { return _animations; }
- (void)setViewAnimations:(NSArray *)a { [_animations autorelease]; _animations = [a copy]; }

static NSRect
frame_of(id target)
{
    return [target isKindOfClass:[NSWindow class]] ? [target frame] : [(NSView *)target frame];
}

- (void)startAnimation
{
    [_starts release];
    _starts = [[NSMutableArray alloc] init];
    for (NSDictionary *d in _animations) {
        id t = d[NSViewAnimationTargetKey];
        NSValue *s = d[NSViewAnimationStartFrameKey];
        [_starts addObject:s ?: [NSValue valueWithRect:frame_of(t)]];
        NSString *effect = d[NSViewAnimationEffectKey];
        if ([effect isEqualToString:NSViewAnimationFadeInEffect]) {
            if ([t isKindOfClass:[NSWindow class]])
                [t orderFront:nil];
            else
                [t setHidden:NO];
        }
    }
    [super startAnimation];
}

- (void)setCurrentProgress:(NSAnimationProgress)p
{
    [super setCurrentProgress:p];
    float v = [self currentValue];
    NSUInteger i = 0;
    for (NSDictionary *d in _animations) {
        id t = d[NSViewAnimationTargetKey];
        NSRect a = i < [_starts count] ? [_starts[i] rectValue] : frame_of(t);
        i++;
        NSValue *e = d[NSViewAnimationEndFrameKey];
        if (e) {
            NSRect b = [e rectValue];
            NSRect r = NSMakeRect(a.origin.x + (b.origin.x - a.origin.x) * v, a.origin.y + (b.origin.y - a.origin.y) * v,
                                  a.size.width + (b.size.width - a.size.width) * v,
                                  a.size.height + (b.size.height - a.size.height) * v);
            if ([t isKindOfClass:[NSWindow class]])
                [t setFrame:r display:YES];
            else
                [(NSView *)t setFrame:r];
        }
        NSString *effect = d[NSViewAnimationEffectKey];
        if ([effect isEqualToString:NSViewAnimationFadeOutEffect] && p >= 1) {
            if ([t isKindOfClass:[NSWindow class]])
                [t orderOut:nil];
            else
                [t setHidden:YES];
        }
    }
}

@end
