/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What WebKit asks of Core Animation beyond its public classes:
 *   - CAPresentationModifier and its group: values that show in place of a layer's own, or on top of them, without a
 *     change to the layer. WebKit moves pages' animations with them in the app's process. A value set later shows when
 *     its group is flushed (one without a group: at the next commit).
 *   - +[CATransaction currentState].
 *   - regionBeingDrawn, and why an animation wants many frames.
 * (-[CALayer inheritsTiming] is in CALayer.m and CAPlay.m, +[CAContext setAllowsCGSConnections:] in CARemote.m.)
 */
#import "CAPlay_Finch.h"
#import <objc/runtime.h>
#include <pthread.h>

@interface CATransaction (FinchPhases)
+ (void)addCommitHandler:(void (^)(void))block forPhase:(int)phase;
@end

@class CAPresentationModifier;

__attribute__((visibility("default")))
@interface CAPresentationModifierGroup : NSObject
@property (nonatomic) BOOL updatesAsynchronously;
@property (nonatomic, readonly) NSUInteger count;
@property (nonatomic, readonly) NSUInteger capacity;
+ (instancetype)groupWithCapacity:(NSUInteger)capacity;
- (void)flush;
- (void)flushWithTargetTime:(double)targetTime;
- (void)flushLocally;
- (void)flushLocallyWithTargetTime:(double)targetTime;
- (void)flushWithTransaction;
- (void)flushWithTransactionAndTargetTime:(double)targetTime;
@end

__attribute__((visibility("default")))
@interface CAPresentationModifier : NSObject
@property (nonatomic, copy, readonly) NSString *keyPath;
@property (nonatomic, getter=isEnabled) BOOL enabled;
@property (nonatomic, readonly) BOOL additive;
@property (nonatomic, readonly) CAPresentationModifierGroup *group;
@property (nonatomic, strong) id value;
- (void)_finchShow;
- (void)_finchApplyTo:(CALayer *)presentation;
- (void)_finchAddLayer:(CALayer *)layer;
- (void)_finchRemoveLayer:(CALayer *)layer;
@end

#pragma mark - Groups

@implementation CAPresentationModifierGroup {
    NSUInteger _capacity;
    NSHashTable *_modifiers;
}

+ (instancetype)groupWithCapacity:(NSUInteger)capacity
{
    CAPresentationModifierGroup *g = [[[self alloc] init] autorelease];
    g->_capacity = capacity;
    return g;
}

- (instancetype)init
{
    if ((self = [super init]))
        _modifiers = [[NSHashTable weakObjectsHashTable] retain];
    return self;
}

- (void)dealloc
{
    [_modifiers release];
    [super dealloc];
}

- (NSUInteger)capacity { return _capacity; }
- (NSUInteger)count { @synchronized(self) { return [_modifiers count]; } }
- (void)_finchAdd:(CAPresentationModifier *)m { @synchronized(self) { [_modifiers addObject:m]; } }

/* All at once, from any thread. (Finch's screens show a change as soon as they can: there is no time to aim for.) */
- (void)flush
{
    NSArray *all;
    @synchronized(self) { all = [_modifiers allObjects]; }
    FinchLayerLock();
    for (CAPresentationModifier *m in all)
        [m _finchShow];
    FinchLayerUnlock();
}
- (void)flushWithTargetTime:(double)t { [self flush]; }
- (void)flushLocally { [self flush]; }
- (void)flushLocallyWithTargetTime:(double)t { [self flush]; }

/* With the changes to layers of the transaction that is open. */
- (void)flushWithTransaction { [CATransaction addCommitHandler:^{ [self flush]; } forPhase:1]; }
- (void)flushWithTransactionAndTargetTime:(double)t { [self flushWithTransaction]; }

@end

#pragma mark - Modifiers

@implementation CAPresentationModifier {
    id _value, _shown; /* _shown nil: the layer shows its own */
    NSHashTable<CALayer *> *_layers;
}

- (instancetype)initWithKeyPath:(NSString *)keyPath initialValue:(id)value initialVelocity:(id)velocity additive:(BOOL)additive
   preferredFrameRateRangeMaximum:(NSInteger)maximum group:(CAPresentationModifierGroup *)group
{
    if ((self = [super init])) {
        _keyPath = [keyPath copy];
        _value = [value retain];
        _shown = [value retain];
        _additive = additive;
        _enabled = YES;
        _layers = [[NSHashTable weakObjectsHashTable] retain];
        _group = [group retain];
        [group _finchAdd:self];
    }
    return self;
}

- (instancetype)initWithKeyPath:(NSString *)keyPath initialValue:(id)value additive:(BOOL)additive group:(CAPresentationModifierGroup *)group
{
    return [self initWithKeyPath:keyPath initialValue:value initialVelocity:nil additive:additive preferredFrameRateRangeMaximum:0 group:group];
}

- (instancetype)initWithKeyPath:(NSString *)keyPath initialValue:(id)value additive:(BOOL)additive
{
    return [self initWithKeyPath:keyPath initialValue:value additive:additive group:nil];
}

- (void)dealloc
{
    [_keyPath release];
    [_value release];
    [_shown release];
    [_layers release];
    [_group release];
    [super dealloc];
}

- (void)_finchLater
{
    if (!_group)
        [CATransaction addCommitHandler:^{ [self _finchShow]; } forPhase:1];
}

- (id)value
{
    @synchronized(self) { return [[_value retain] autorelease]; }
}
- (void)setValue:(id)value
{
    @synchronized(self) {
        [_value autorelease];
        _value = [value retain];
    }
    [self _finchLater];
}
- (void)setValue:(id)value velocity:(id)velocity { self.value = value; }

- (void)setEnabled:(BOOL)flag
{
    _enabled = flag;
    [self _finchLater];
}

- (void)_finchShow
{
    FinchLayerLock();
    id value = _enabled ? self.value : nil;
    NSArray *layers = value == _shown || [value isEqual:_shown] ? nil : [_layers allObjects];
    [_shown autorelease];
    _shown = [value retain];
    FinchLayerUnlock();
    if (!layers.count)
        return;
    /* (windows are drawn on the main thread) */
    if (pthread_main_np())
        [layers makeObjectsPerformSelector:@selector(_finchChanged)];
    else
        dispatch_async(dispatch_get_main_queue(), ^{ [layers makeObjectsPerformSelector:@selector(_finchChanged)]; });
}

- (void)_finchApplyTo:(CALayer *)presentation
{
    if (!_shown)
        return;
    id now = _additive ? [presentation valueForKeyPath:_keyPath] : nil;
    [presentation setValue:now ? FinchValueSum(now, _shown) : _shown forKeyPath:_keyPath];
}

- (void)_finchAddLayer:(CALayer *)layer { [_layers addObject:layer]; }
- (void)_finchRemoveLayer:(CALayer *)layer { [_layers removeObject:layer]; }

@end

static char modifiers_key;

void
FinchLayerApplyModifiers(CALayer *layer, CALayer *presentation)
{
    for (CAPresentationModifier *m in objc_getAssociatedObject(layer, &modifiers_key))
        [m _finchApplyTo:presentation];
}

@implementation CALayer (WebKit)

- (void)_finchSetModifiers:(NSArray *)modifiers
{
    objc_setAssociatedObject(self, &modifiers_key, modifiers, OBJC_ASSOCIATION_RETAIN);
    [self _finchSetModified:modifiers.count != 0];
}

- (void)addPresentationModifier:(CAPresentationModifier *)modifier
{
    if (!modifier)
        return;
    FinchLayerLock();
    NSArray *now = objc_getAssociatedObject(self, &modifiers_key) ?: @[];
    if ([now indexOfObjectIdenticalTo:modifier] == NSNotFound) {
        [self _finchSetModifiers:[now arrayByAddingObject:modifier]];
        [modifier _finchAddLayer:self];
    }
    FinchLayerUnlock();
    [self _finchChanged];
}

- (void)removePresentationModifier:(CAPresentationModifier *)modifier
{
    FinchLayerLock();
    NSMutableArray *left = [[objc_getAssociatedObject(self, &modifiers_key) mutableCopy] autorelease];
    [left removeObjectIdenticalTo:modifier];
    [self _finchSetModifiers:left.count ? left : nil];
    [modifier _finchRemoveLayer:self];
    FinchLayerUnlock();
    [self _finchChanged];
}

/* The part of a layer that is being drawn, as a window server region: NULL, as Finch always draws all of it. */
- (void *)regionBeingDrawn { return NULL; }

@end

#pragma mark - Transactions

@implementation CATransaction (WebKit)

/* 0: none open; 1: the implicit one, 2: one that was begun (whichever is outermost); and 8 while it is committed,
 * with 16 once the contexts' trees are.
 * (Unlike Apple's, a change to a layer that is in no tree that shows doesn't open one.) */
+ (unsigned)currentState { return FinchTransactionState(); }

@end

#pragma mark - Animations

@implementation CAAnimation (WebKit)

/* A number for who wants many frames a second: kept, since Finch has nobody to tell it to. */
- (unsigned)highFrameRateReason { return [[self valueForKey:@"_finchHighFrameRateReason"] unsignedIntValue]; }
- (void)setHighFrameRateReason:(unsigned)reason { [self setValue:@(reason) forKey:@"_finchHighFrameRateReason"]; }

@end
