/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Symbols' Objective-C classes: symbol effects, content transitions and their options.
 * They are plain values, as Apple's are: nothing overrides -isEqual: or -description, every
 * factory and "with" method makes a new object, and an effect's archive holds only its type
 * (its direction, layers and so on aren't archived, and decode as the defaults).
 *
 * The underscored properties are the ones AppKit reads; their names and numbers are Apple's.
 */
#import <Symbols/Symbols.h>

#define SELF_COPY(T) T *c = [super copyWithZone:zone]

enum { TypeVariableColor = 1, TypePulse, TypeBounce, TypeScale, TypeAppear, TypeDisappear, TypeReplace, TypeAutomatic,
       TypeWiggle, TypeRotate, TypeMagicReplace, TypeBreathe, TypeDrawOn, TypeDrawOff };
enum { ByLayer = 1, WholeSymbol, Individually };
enum { RepeatDefault, RepeatForever, RepeatCount };

#pragma mark - Repeat behaviour

@interface NSSymbolEffectOptionsRepeatBehavior ()
@property (nonatomic) NSInteger _repeatBehavior;
@property (nonatomic) NSInteger _repeatCount;
@property (nonatomic, retain) NSNumber *_repeatDelay;
@property (nonatomic) BOOL _prefersContinuous;
+ (instancetype)behavior;
@end

@implementation NSSymbolEffectOptionsRepeatBehavior
@synthesize _prefersContinuous = _prefersContinuous, _repeatBehavior = _repeatBehavior, _repeatCount = _repeatCount,
            _repeatDelay = _repeatDelay;

+ (BOOL)supportsSecureCoding { return YES; }

+ (instancetype)behavior
{
    NSSymbolEffectOptionsRepeatBehavior *b = [[[self alloc] init] autorelease];
    b->_repeatCount = 1;
    return b;
}
+ (instancetype)behaviorPeriodic
{
    NSSymbolEffectOptionsRepeatBehavior *b = [self behavior];
    b->_repeatBehavior = RepeatForever;
    return b;
}
+ (instancetype)behaviorPeriodicWithCount:(NSInteger)count
{
    NSSymbolEffectOptionsRepeatBehavior *b = [self behavior];
    b->_repeatBehavior = RepeatCount;
    b->_repeatCount = count;
    return b;
}
+ (instancetype)behaviorPeriodicWithDelay:(double)delay
{
    NSSymbolEffectOptionsRepeatBehavior *b = [self behaviorPeriodic];
    b._repeatDelay = @(delay);
    return b;
}
+ (instancetype)behaviorPeriodicWithCount:(NSInteger)count delay:(double)delay
{
    NSSymbolEffectOptionsRepeatBehavior *b = [self behaviorPeriodicWithCount:count];
    b._repeatDelay = @(delay);
    return b;
}
+ (instancetype)behaviorContinuous
{
    NSSymbolEffectOptionsRepeatBehavior *b = [self behaviorPeriodic];
    b->_prefersContinuous = YES;
    return b;
}
- (id)copyWithZone:(NSZone *)zone
{
    NSSymbolEffectOptionsRepeatBehavior *c = [[[self class] allocWithZone:zone] init];
    c->_repeatBehavior = _repeatBehavior;
    c->_repeatCount = _repeatCount;
    c->_repeatDelay = [_repeatDelay retain];
    c->_prefersContinuous = _prefersContinuous;
    return c;
}
- (void)encodeWithCoder:(NSCoder *)coder
{
    [coder encodeInteger:_repeatBehavior forKey:@"_repeatBehavior"];
    [coder encodeInteger:_repeatCount forKey:@"_repeatCount"];
    [coder encodeObject:_repeatDelay forKey:@"_repeatDelay"];
    [coder encodeBool:_prefersContinuous forKey:@"_prefersContinuous"];
}
- (instancetype)initWithCoder:(NSCoder *)coder
{
    if ((self = [super init])) {
        _repeatBehavior = [coder decodeIntegerForKey:@"_repeatBehavior"];
        _repeatCount = [coder decodeIntegerForKey:@"_repeatCount"];
        _repeatDelay = [[coder decodeObjectOfClass:[NSNumber class] forKey:@"_repeatDelay"] retain];
        _prefersContinuous = [coder decodeBoolForKey:@"_prefersContinuous"];
    }
    return self;
}
- (void)dealloc
{
    [_repeatDelay release];
    [super dealloc];
}
@end

/* The behaviour's older, private spelling. */
__attribute__((visibility("default")))
@interface _NSSymbolEffectOptionsRepeatStyle : NSObject <NSCopying, NSSecureCoding>
@property (nonatomic, retain) NSSymbolEffectOptionsRepeatBehavior *_backing;
@end

@implementation _NSSymbolEffectOptionsRepeatStyle
@synthesize _backing = _backing;

+ (BOOL)supportsSecureCoding { return YES; }
static id
style(Class class, NSSymbolEffectOptionsRepeatBehavior *behavior)
{
    _NSSymbolEffectOptionsRepeatStyle *s = [[[class alloc] init] autorelease];
    s._backing = behavior;
    return s;
}
+ (instancetype)style { return style(self, [NSSymbolEffectOptionsRepeatBehavior behavior]); }
+ (instancetype)stylePeriodic { return style(self, [NSSymbolEffectOptionsRepeatBehavior behaviorPeriodic]); }
+ (instancetype)styleContinuous { return style(self, [NSSymbolEffectOptionsRepeatBehavior behaviorContinuous]); }
+ (instancetype)stylePeriodicWithCount:(NSInteger)count
{
    return style(self, [NSSymbolEffectOptionsRepeatBehavior behaviorPeriodicWithCount:count]);
}
+ (instancetype)stylePeriodicWithDelay:(double)delay
{
    return style(self, [NSSymbolEffectOptionsRepeatBehavior behaviorPeriodicWithDelay:delay]);
}
+ (instancetype)stylePeriodicWithCount:(NSInteger)count delay:(double)delay
{
    return style(self, [NSSymbolEffectOptionsRepeatBehavior behaviorPeriodicWithCount:count delay:delay]);
}
- (id)copyWithZone:(NSZone *)zone
{
    _NSSymbolEffectOptionsRepeatStyle *c = [[[self class] allocWithZone:zone] init];
    c->_backing = [_backing copyWithZone:zone];
    return c;
}
- (void)encodeWithCoder:(NSCoder *)coder { [_backing encodeWithCoder:coder]; }
- (instancetype)initWithCoder:(NSCoder *)coder
{
    if ((self = [super init]))
        _backing = [[NSSymbolEffectOptionsRepeatBehavior alloc] initWithCoder:coder];
    return self;
}
- (void)dealloc
{
    [_backing release];
    [super dealloc];
}
@end

#pragma mark - Options

@interface NSSymbolEffectOptions ()
@property (nonatomic) double _speed;
@property (nonatomic) NSInteger _repeatBehavior;
@property (nonatomic) NSInteger _repeatCount;
@property (nonatomic, retain) NSNumber *_repeatDelay;
@property (nonatomic) BOOL _prefersContinuous;
@end

@implementation NSSymbolEffectOptions
@synthesize _prefersContinuous = _prefersContinuous, _speed = _speed, _repeatBehavior = _repeatBehavior,
            _repeatCount = _repeatCount, _repeatDelay = _repeatDelay;

+ (BOOL)supportsSecureCoding { return YES; }

+ (instancetype)options
{
    NSSymbolEffectOptions *o = [[[self alloc] init] autorelease];
    o->_speed = 1;
    o->_repeatCount = 1;
    return o;
}
+ (instancetype)optionsWithRepeating { return [[self options] optionsWithRepeating]; }
+ (instancetype)optionsWithRepeatingDelay:(double)delay { return [[self options] optionsWithRepeatingDelay:delay]; }
+ (instancetype)optionsWithNonRepeating { return [[self options] optionsWithNonRepeating]; }
+ (instancetype)optionsWithRepeatCount:(NSInteger)count { return [[self options] optionsWithRepeatCount:count]; }
+ (instancetype)optionsWithRepeatCount:(NSInteger)count delay:(double)delay
{
    return [[self options] optionsWithRepeatCount:count delay:delay];
}
+ (instancetype)optionsWithSpeed:(double)speed { return [[self options] optionsWithSpeed:speed]; }
+ (instancetype)optionsWithRepeatBehavior:(NSSymbolEffectOptionsRepeatBehavior *)behavior
{
    return [[self options] optionsWithRepeatBehavior:behavior];
}
+ (instancetype)_optionsWithRepeatStyle:(_NSSymbolEffectOptionsRepeatStyle *)style
{
    return [[self options] optionsWithRepeatBehavior:style._backing];
}

/* (these three keep a delay set before) */
- (instancetype)optionsWithRepeating
{
    NSSymbolEffectOptions *o = [[self copy] autorelease];
    o->_repeatBehavior = RepeatForever;
    o->_prefersContinuous = NO;
    return o;
}
- (instancetype)optionsWithRepeatCount:(NSInteger)count
{
    NSSymbolEffectOptions *o = [[self copy] autorelease];
    o->_repeatBehavior = RepeatCount;
    o->_repeatCount = count;
    o->_prefersContinuous = NO;
    return o;
}
- (instancetype)optionsWithNonRepeating { return [self optionsWithRepeatCount:1]; }

- (instancetype)optionsWithRepeatingDelay:(double)delay
{
    NSSymbolEffectOptions *o = [self optionsWithRepeating];
    o._repeatDelay = @(delay);
    return o;
}
- (instancetype)optionsWithRepeatCount:(NSInteger)count delay:(double)delay
{
    NSSymbolEffectOptions *o = [self optionsWithRepeatCount:count];
    o._repeatDelay = @(delay);
    return o;
}
- (instancetype)optionsWithSpeed:(double)speed
{
    NSSymbolEffectOptions *o = [[self copy] autorelease];
    o->_speed = speed;
    return o;
}
- (instancetype)optionsWithRepeatBehavior:(NSSymbolEffectOptionsRepeatBehavior *)behavior
{
    NSSymbolEffectOptions *o = [[self copy] autorelease];
    o->_repeatBehavior = behavior._repeatBehavior;
    o->_repeatCount = behavior._repeatCount;
    o._repeatDelay = behavior._repeatDelay;
    o->_prefersContinuous = behavior._prefersContinuous;
    return o;
}
- (instancetype)_optionsWithRepeatStyle:(_NSSymbolEffectOptionsRepeatStyle *)style
{
    return [self optionsWithRepeatBehavior:style._backing];
}

- (id)copyWithZone:(NSZone *)zone
{
    NSSymbolEffectOptions *c = [[[self class] allocWithZone:zone] init];
    c->_speed = _speed;
    c->_repeatBehavior = _repeatBehavior;
    c->_repeatCount = _repeatCount;
    c->_repeatDelay = [_repeatDelay retain];
    c->_prefersContinuous = _prefersContinuous;
    return c;
}
- (void)encodeWithCoder:(NSCoder *)coder
{
    [coder encodeDouble:_speed forKey:@"_speed"];
    [coder encodeInteger:_repeatBehavior forKey:@"_repeatBehavior"];
    [coder encodeInteger:_repeatCount forKey:@"_repeatCount"];
    [coder encodeObject:_repeatDelay forKey:@"_repeatDelay"];
    [coder encodeBool:_prefersContinuous forKey:@"_prefersContinuous"];
}
- (instancetype)initWithCoder:(NSCoder *)coder
{
    if ((self = [super init])) {
        _speed = [coder decodeDoubleForKey:@"_speed"];
        _repeatBehavior = [coder decodeIntegerForKey:@"_repeatBehavior"];
        _repeatCount = [coder decodeIntegerForKey:@"_repeatCount"];
        _repeatDelay = [[coder decodeObjectOfClass:[NSNumber class] forKey:@"_repeatDelay"] retain];
        _prefersContinuous = [coder decodeBoolForKey:@"_prefersContinuous"];
    }
    return self;
}
- (void)dealloc
{
    [_repeatDelay release];
    [super dealloc];
}
@end

#pragma mark - Effects

@interface NSSymbolEffect ()
@property (nonatomic, readonly) NSInteger _effectType;
+ (instancetype)_effectWithType:(NSInteger)type;
- (void)_setEffectType:(NSInteger)type;
@end

@implementation NSSymbolEffect
@synthesize _effectType = _effectType;

+ (BOOL)supportsSecureCoding { return YES; }
+ (instancetype)_effectWithType:(NSInteger)type
{
    NSSymbolEffect *e = [[[self alloc] init] autorelease];
    e->_effectType = type;
    return e;
}
- (void)_setEffectType:(NSInteger)type { _effectType = type; }
- (id)copyWithZone:(NSZone *)zone
{
    NSSymbolEffect *c = [[[self class] allocWithZone:zone] init];
    c->_effectType = _effectType;
    return c;
}
- (void)encodeWithCoder:(NSCoder *)coder { [coder encodeInteger:_effectType forKey:@"_effectType"]; }
- (instancetype)initWithCoder:(NSCoder *)coder
{
    if ((self = [super init]))
        _effectType = [coder decodeIntegerForKey:@"_effectType"];
    return self;
}
@end

/* A copy with one property changed. */
#define WITH(METHOD, T, IVAR, VALUE) \
    -(instancetype)METHOD                 \
    {                                     \
        T *e = [[self copy] autorelease]; \
        e->IVAR = VALUE;                  \
        return e;                         \
    }
#define LAYERS(T)                                              \
    WITH(effectWithByLayer, T, _layerBehavior, ByLayer)         \
    WITH(effectWithWholeSymbol, T, _layerBehavior, WholeSymbol)
/* A new one with one property set. */
#define MAKE(METHOD, T, IVAR, VALUE) \
    +(instancetype)METHOD            \
    {                                \
        T *e = [self effect];        \
        e->IVAR = VALUE;             \
        return e;                    \
    }

@interface NSSymbolPulseEffect ()
@property (nonatomic) NSInteger _layerBehavior;
@end
@implementation NSSymbolPulseEffect
@synthesize _layerBehavior = _layerBehavior;
+ (instancetype)effect { return [self _effectWithType:TypePulse]; }
LAYERS(NSSymbolPulseEffect)
- (id)copyWithZone:(NSZone *)zone
{
    SELF_COPY(NSSymbolPulseEffect);
    c->_layerBehavior = _layerBehavior;
    return c;
}
@end

@interface NSSymbolBounceEffect ()
@property (nonatomic) NSInteger _direction;
@property (nonatomic) NSInteger _layerBehavior;
@end
@implementation NSSymbolBounceEffect
@synthesize _layerBehavior = _layerBehavior, _direction = _direction;
+ (instancetype)effect { return [self _effectWithType:TypeBounce]; }
MAKE(bounceUpEffect, NSSymbolBounceEffect, _direction, 1)
MAKE(bounceDownEffect, NSSymbolBounceEffect, _direction, 2)
LAYERS(NSSymbolBounceEffect)
- (id)copyWithZone:(NSZone *)zone
{
    SELF_COPY(NSSymbolBounceEffect);
    c->_layerBehavior = _layerBehavior;
    c->_direction = _direction;
    return c;
}
@end

@interface NSSymbolVariableColorEffect ()
@property (nonatomic) NSInteger _fillStyle;     /* 1 one layer at a time, 2 filling up */
@property (nonatomic) NSInteger _playbackStyle; /* 1 reversing, 2 not */
@property (nonatomic) NSInteger _inactiveStyle; /* 1 hidden, 2 dimmed */
@end
@implementation NSSymbolVariableColorEffect
@synthesize _inactiveStyle = _inactiveStyle, _playbackStyle = _playbackStyle, _fillStyle = _fillStyle;
+ (instancetype)effect { return [self _effectWithType:TypeVariableColor]; }
WITH(effectWithIterative, NSSymbolVariableColorEffect, _fillStyle, 1)
WITH(effectWithCumulative, NSSymbolVariableColorEffect, _fillStyle, 2)
WITH(effectWithReversing, NSSymbolVariableColorEffect, _playbackStyle, 1)
WITH(effectWithNonReversing, NSSymbolVariableColorEffect, _playbackStyle, 2)
WITH(effectWithHideInactiveLayers, NSSymbolVariableColorEffect, _inactiveStyle, 1)
WITH(effectWithDimInactiveLayers, NSSymbolVariableColorEffect, _inactiveStyle, 2)
- (id)copyWithZone:(NSZone *)zone
{
    SELF_COPY(NSSymbolVariableColorEffect);
    c->_fillStyle = _fillStyle;
    c->_playbackStyle = _playbackStyle;
    c->_inactiveStyle = _inactiveStyle;
    return c;
}
@end

@interface NSSymbolScaleEffect ()
@property (nonatomic) NSInteger _level;
@property (nonatomic) NSInteger _layerBehavior;
@end
@implementation NSSymbolScaleEffect
@synthesize _layerBehavior = _layerBehavior, _level = _level;
+ (instancetype)effect { return [self _effectWithType:TypeScale]; }
MAKE(scaleUpEffect, NSSymbolScaleEffect, _level, 1)
MAKE(scaleDownEffect, NSSymbolScaleEffect, _level, 2)
LAYERS(NSSymbolScaleEffect)
- (id)copyWithZone:(NSZone *)zone
{
    SELF_COPY(NSSymbolScaleEffect);
    c->_layerBehavior = _layerBehavior;
    c->_level = _level;
    return c;
}
@end

@interface NSSymbolAppearEffect ()
@property (nonatomic) NSInteger _style;
@property (nonatomic) NSInteger _layerBehavior;
@end
@implementation NSSymbolAppearEffect
@synthesize _layerBehavior = _layerBehavior, _style = _style;
+ (instancetype)effect { return [self _effectWithType:TypeAppear]; }
MAKE(appearUpEffect, NSSymbolAppearEffect, _style, 1)
MAKE(appearDownEffect, NSSymbolAppearEffect, _style, 2)
LAYERS(NSSymbolAppearEffect)
- (id)copyWithZone:(NSZone *)zone
{
    SELF_COPY(NSSymbolAppearEffect);
    c->_layerBehavior = _layerBehavior;
    c->_style = _style;
    return c;
}
@end

@interface NSSymbolDisappearEffect ()
@property (nonatomic) NSInteger _style;
@property (nonatomic) NSInteger _layerBehavior;
@end
@implementation NSSymbolDisappearEffect
@synthesize _layerBehavior = _layerBehavior, _style = _style;
+ (instancetype)effect { return [self _effectWithType:TypeDisappear]; }
MAKE(disappearUpEffect, NSSymbolDisappearEffect, _style, 1)
MAKE(disappearDownEffect, NSSymbolDisappearEffect, _style, 2)
LAYERS(NSSymbolDisappearEffect)
- (id)copyWithZone:(NSZone *)zone
{
    SELF_COPY(NSSymbolDisappearEffect);
    c->_layerBehavior = _layerBehavior;
    c->_style = _style;
    return c;
}
@end

@interface NSSymbolWiggleEffect ()
@property (nonatomic) NSInteger _style; /* 1 and 2 turn, 3 moves along _angle, 4 and 5 forward and backward */
@property (nonatomic) double _angle;
@property (nonatomic) NSInteger _layerBehavior;
@end
@implementation NSSymbolWiggleEffect
@synthesize _layerBehavior = _layerBehavior, _style = _style, _angle = _angle;
+ (instancetype)effect { return [self _effectWithType:TypeWiggle]; }
/* Over -180 to 180; the angle itself is kept as given. */
+ (double)_normalizeAngle:(double)angle
{
    if (angle > -180 && angle <= 180)
        return angle;
    double a = fmod(angle, 360);
    return a > 180 ? a - 360 : a <= -180 ? a + 360 : a;
}
MAKE(wiggleClockwiseEffect, NSSymbolWiggleEffect, _style, 1)
MAKE(wiggleCounterClockwiseEffect, NSSymbolWiggleEffect, _style, 2)
MAKE(wiggleForwardEffect, NSSymbolWiggleEffect, _style, 4)
MAKE(wiggleBackwardEffect, NSSymbolWiggleEffect, _style, 5)
+ (instancetype)wiggleCustomAngleEffect:(double)angle
{
    NSSymbolWiggleEffect *e = [self effect];
    e->_style = 3;
    e->_angle = angle;
    return e;
}
+ (instancetype)wiggleLeftEffect { return [self wiggleCustomAngleEffect:180]; }
+ (instancetype)wiggleRightEffect { return [self wiggleCustomAngleEffect:0]; }
+ (instancetype)wiggleUpEffect { return [self wiggleCustomAngleEffect:-90]; }
+ (instancetype)wiggleDownEffect { return [self wiggleCustomAngleEffect:90]; }
LAYERS(NSSymbolWiggleEffect)
- (id)copyWithZone:(NSZone *)zone
{
    SELF_COPY(NSSymbolWiggleEffect);
    c->_layerBehavior = _layerBehavior;
    c->_style = _style;
    c->_angle = _angle;
    return c;
}
@end

@interface NSSymbolRotateEffect ()
@property (nonatomic) NSInteger _isClockwise; /* 1 clockwise, 2 counter-clockwise */
@property (nonatomic) NSInteger _layerBehavior;
@end
@implementation NSSymbolRotateEffect
@synthesize _layerBehavior = _layerBehavior, _isClockwise = _isClockwise;
+ (instancetype)effect { return [self _effectWithType:TypeRotate]; }
MAKE(rotateClockwiseEffect, NSSymbolRotateEffect, _isClockwise, 1)
MAKE(rotateCounterClockwiseEffect, NSSymbolRotateEffect, _isClockwise, 2)
LAYERS(NSSymbolRotateEffect)
- (id)copyWithZone:(NSZone *)zone
{
    SELF_COPY(NSSymbolRotateEffect);
    c->_layerBehavior = _layerBehavior;
    c->_isClockwise = _isClockwise;
    return c;
}
@end

@interface NSSymbolBreatheEffect ()
@property (nonatomic) NSInteger _style; /* 1 pulse, 2 plain */
@property (nonatomic) NSInteger _layerBehavior;
@end
@implementation NSSymbolBreatheEffect
@synthesize _layerBehavior = _layerBehavior, _style = _style;
+ (instancetype)effect { return [self _effectWithType:TypeBreathe]; }
MAKE(breathePulseEffect, NSSymbolBreatheEffect, _style, 1)
MAKE(breathePlainEffect, NSSymbolBreatheEffect, _style, 2)
+ (instancetype)breatheByDimmingEffect { return [self breathePulseEffect]; }
+ (instancetype)breatheByScalingEffect { return [self breathePlainEffect]; }
LAYERS(NSSymbolBreatheEffect)
- (id)copyWithZone:(NSZone *)zone
{
    SELF_COPY(NSSymbolBreatheEffect);
    c->_layerBehavior = _layerBehavior;
    c->_style = _style;
    return c;
}
@end

@interface NSSymbolDrawOnEffect ()
@property (nonatomic) NSInteger _layerBehavior;
@end
@implementation NSSymbolDrawOnEffect
@synthesize _layerBehavior = _layerBehavior;
+ (instancetype)effect { return [self _effectWithType:TypeDrawOn]; }
LAYERS(NSSymbolDrawOnEffect)
WITH(effectWithIndividually, NSSymbolDrawOnEffect, _layerBehavior, Individually)
- (id)copyWithZone:(NSZone *)zone
{
    SELF_COPY(NSSymbolDrawOnEffect);
    c->_layerBehavior = _layerBehavior;
    return c;
}
@end

@interface NSSymbolDrawOffEffect ()
@property (nonatomic) NSInteger _layerBehavior;
@property (nonatomic) NSInteger _isReversed; /* 1 reversed, 2 not */
@end
@implementation NSSymbolDrawOffEffect
@synthesize _layerBehavior = _layerBehavior, _isReversed = _isReversed;
+ (instancetype)effect { return [self _effectWithType:TypeDrawOff]; }
LAYERS(NSSymbolDrawOffEffect)
WITH(effectWithIndividually, NSSymbolDrawOffEffect, _layerBehavior, Individually)
WITH(effectWithReversed, NSSymbolDrawOffEffect, _isReversed, 1)
WITH(effectWithNonReversed, NSSymbolDrawOffEffect, _isReversed, 2)
- (id)copyWithZone:(NSZone *)zone
{
    SELF_COPY(NSSymbolDrawOffEffect);
    c->_layerBehavior = _layerBehavior;
    c->_isReversed = _isReversed;
    return c;
}
@end

#pragma mark - Content transitions

@interface NSSymbolContentTransition ()
@property (nonatomic, readonly) NSInteger _effectType;
+ (instancetype)_transitionWithType:(NSInteger)type;
@end

@implementation NSSymbolContentTransition
@synthesize _effectType = _effectType;

+ (BOOL)supportsSecureCoding { return YES; }
+ (instancetype)_transitionWithType:(NSInteger)type
{
    NSSymbolContentTransition *t = [[[self alloc] init] autorelease];
    t->_effectType = type;
    return t;
}
- (id)copyWithZone:(NSZone *)zone
{
    NSSymbolContentTransition *c = [[[self class] allocWithZone:zone] init];
    c->_effectType = _effectType;
    return c;
}
- (void)encodeWithCoder:(NSCoder *)coder { [coder encodeInteger:_effectType forKey:@"_effectType"]; }
- (instancetype)initWithCoder:(NSCoder *)coder
{
    if ((self = [super init]))
        _effectType = [coder decodeIntegerForKey:@"_effectType"];
    return self;
}
@end

@interface NSSymbolReplaceContentTransition ()
@property (nonatomic) NSInteger _style; /* 1 down-up, 2 up-up, 3 off-up */
@property (nonatomic) NSInteger _layerBehavior;
@end

@interface NSSymbolMagicReplaceContentTransition ()
@property (nonatomic, retain) NSSymbolReplaceContentTransition *_fallback;
+ (instancetype)transitionWithFallback:(NSSymbolReplaceContentTransition *)fallback;
@end

@implementation NSSymbolReplaceContentTransition
@synthesize _layerBehavior = _layerBehavior, _style = _style;
+ (instancetype)transition { return [self _transitionWithType:TypeReplace]; }
static id
replace(Class class, NSInteger style)
{
    NSSymbolReplaceContentTransition *t = [class transition];
    t->_style = style;
    return t;
}
+ (instancetype)replaceDownUpTransition { return replace(self, 1); }
+ (instancetype)replaceUpUpTransition { return replace(self, 2); }
+ (instancetype)replaceOffUpTransition { return replace(self, 3); }
WITH(transitionWithByLayer, NSSymbolReplaceContentTransition, _layerBehavior, ByLayer)
WITH(transitionWithWholeSymbol, NSSymbolReplaceContentTransition, _layerBehavior, WholeSymbol)
+ (NSSymbolMagicReplaceContentTransition *)magicTransitionWithFallback:(NSSymbolReplaceContentTransition *)fallback
{
    return [NSSymbolMagicReplaceContentTransition transitionWithFallback:fallback];
}
- (id)copyWithZone:(NSZone *)zone
{
    SELF_COPY(NSSymbolReplaceContentTransition);
    c->_layerBehavior = _layerBehavior;
    c->_style = _style;
    return c;
}
@end

@implementation NSSymbolMagicReplaceContentTransition
@synthesize _fallback = _fallback;
+ (instancetype)transition { return [self _transitionWithType:TypeMagicReplace]; }
+ (instancetype)transitionWithFallback:(NSSymbolReplaceContentTransition *)fallback
{
    NSSymbolMagicReplaceContentTransition *t = [self transition];
    t._fallback = fallback;
    return t;
}
- (id)copyWithZone:(NSZone *)zone
{
    SELF_COPY(NSSymbolMagicReplaceContentTransition);
    c->_fallback = [_fallback retain];
    return c;
}
- (void)dealloc
{
    [_fallback release];
    [super dealloc];
}
@end

@implementation NSSymbolAutomaticContentTransition
+ (instancetype)transition { return [self _transitionWithType:TypeAutomatic]; }
@end

#pragma mark - For the Swift types (Symbols.swift)

/* (returns it retained, as Swift takes a function's result) */
__attribute__((visibility("hidden"))) NSSymbolEffectOptions *
FinchSymbolsMakeOptions(double speed, NSInteger behavior, NSInteger count, BOOL hasDelay, double delay, BOOL continuous)
{
    NSSymbolEffectOptions *o = [[NSSymbolEffectOptions optionsWithSpeed:speed] retain];
    o._repeatBehavior = behavior;
    o._repeatCount = count;
    o._repeatDelay = hasDelay ? @(delay) : nil;
    o._prefersContinuous = continuous;
    return o;
}
