/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* SceneKit: animations as apps have them. How they play is in SCNPlaying.m. */
#import "SCN_Finch.h"

#pragma mark - Timing

@implementation SCNTimingFunction { float _c[4]; BOOL _linear; }
+ (instancetype)_finchCurve:(const float *)c
{
    SCNTimingFunction *f = [self new];
    f->_linear = !c;
    if (c) memcpy(f->_c, c, sizeof f->_c);
    return f;
}
+ (SCNTimingFunction *)functionWithTimingMode:(SCNActionTimingMode)mode
{
    static const float curves[][4] = { { 0.42f, 0, 1, 1 }, { 0, 0, 0.58f, 1 }, { 0.42f, 0, 0.58f, 1 } };
    return [self _finchCurve:mode >= SCNActionTimingModeEaseIn && mode <= SCNActionTimingModeEaseInEaseOut ? curves[mode - 1] : NULL];
}
+ (SCNTimingFunction *)functionWithCAMediaTimingFunction:(CAMediaTimingFunction *)from
{
    if (!from) return nil;
    float c[4];
    [from getControlPointAtIndex:1 values:c];
    [from getControlPointAtIndex:2 values:c + 2];
    return [self _finchCurve:c];
}
- (CAMediaTimingFunction *)_finchFunction
{
    return _linear ? [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear] : [CAMediaTimingFunction functionWithControlPoints:_c[0] :_c[1] :_c[2] :_c[3]];
}
+ (BOOL)supportsSecureCoding { return YES; }
- (void)encodeWithCoder:(NSCoder *)c
{
    id curve = _linear ? @"linear" : @{ @"c0": @(_c[0]), @"c1": @(_c[1]), @"c2": @(_c[2]), @"c3": @(_c[3]) };
    [c encodeObject:curve forKey:@"c3dTimingFunction"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
    if (!(self = [super init])) return nil;
    NSDictionary *curve = FSCNTakeAny(c, [NSSet setWithObjects:NSDictionary.class, NSString.class, NSNumber.class, nil], @"c3dTimingFunction");
    _linear = ![curve isKindOfClass:NSDictionary.class];
    for (int i = 0; !_linear && i < 4; i++) {
        NSNumber *part = curve[[NSString stringWithFormat:@"c%d", i]];
        if (![part isKindOfClass:NSNumber.class]) return nil;
        _c[i] = part.floatValue;
    }
    return self;
}
@end

@implementation SCNAnimationEvent
@synthesize _finchTime = _time, _finchBlock = _block;
+ (instancetype)animationEventWithKeyTime:(CGFloat)time block:(SCNAnimationEventBlock)block
{
    SCNAnimationEvent *e = [self new];
    e->_time = time;
    e->_block = [block copy];
    return e;
}
@end

#pragma mark - What Core Animation's have besides

@implementation CAAnimation (SceneKitAdditions)
+ (CAAnimation *)animationWithSCNAnimation:(SCNAnimation *)animation { return [animation _finchCAAnimation]; }
- (BOOL)usesSceneTimeBase { return [[self valueForKey:@"finchSceneTimeBase"] boolValue]; }
- (void)setUsesSceneTimeBase:(BOOL)uses { [self setValue:@(uses) forKey:@"finchSceneTimeBase"]; }
- (CGFloat)fadeInDuration { return [[self valueForKey:@"finchFadeIn"] doubleValue]; }
- (void)setFadeInDuration:(CGFloat)duration { [self setValue:@(duration) forKey:@"finchFadeIn"]; }
- (CGFloat)fadeOutDuration { return [[self valueForKey:@"finchFadeOut"] doubleValue]; }
- (void)setFadeOutDuration:(CGFloat)duration { [self setValue:@(duration) forKey:@"finchFadeOut"]; }
- (NSArray<SCNAnimationEvent *> *)animationEvents { return [self valueForKey:@"finchEvents"]; }
- (void)setAnimationEvents:(NSArray<SCNAnimationEvent *> *)events { [self setValue:[events copy] forKey:@"finchEvents"]; }
@end

#pragma mark - Animations

@implementation SCNAnimation { CAAnimation *_values; }
@synthesize _finchVersion = _version;
/* Every change is seen by the players at the next frame. */
#define KEPT(type, name, setter, keep) \
    - (type)name { return _##name; } \
    - (void)setter:(type)value { _##name = keep; _version++; }
@synthesize duration = _duration, keyPath = _keyPath, timingFunction = _timingFunction, blendInDuration = _blendInDuration, blendOutDuration = _blendOutDuration;
@synthesize removedOnCompletion = _removedOnCompletion, appliedOnCompletion = _appliedOnCompletion, repeatCount = _repeatCount, autoreverses = _autoreverses;
@synthesize startDelay = _startDelay, timeOffset = _timeOffset, fillsForward = _fillsForward, fillsBackward = _fillsBackward, usesSceneTimeBase = _usesSceneTimeBase;
@synthesize animationDidStart = _animationDidStart, animationDidStop = _animationDidStop, animationEvents = _animationEvents, additive = _additive, cumulative = _cumulative;
KEPT(NSTimeInterval, duration, setDuration, value)
KEPT(NSString *, keyPath, setKeyPath, [value copy])
KEPT(SCNTimingFunction *, timingFunction, setTimingFunction, value)
KEPT(NSTimeInterval, blendInDuration, setBlendInDuration, value)
KEPT(NSTimeInterval, blendOutDuration, setBlendOutDuration, value)
KEPT(CGFloat, repeatCount, setRepeatCount, value)
KEPT(NSTimeInterval, startDelay, setStartDelay, value)
KEPT(NSTimeInterval, timeOffset, setTimeOffset, value)
- (void)setAutoreverses:(BOOL)value { _autoreverses = value; _version++; }
- (void)setFillsForward:(BOOL)value { _fillsForward = value; _version++; }
- (void)setFillsBackward:(BOOL)value { _fillsBackward = value; _version++; }
- (void)setAdditive:(BOOL)value { _additive = value; _version++; }
- (void)setCumulative:(BOOL)value { _cumulative = value; _version++; }

+ (SCNAnimation *)animationWithCAAnimation:(CAAnimation *)from
{
    if (!from) return nil;
    SCNAnimation *a = [self new];
    CAAnimation *own = a->_values = [from copy];
    NSString *fill = own.fillMode;
    a->_duration = own.duration;
    a->_repeatCount = own.repeatCount;
    if (own.repeatDuration > 0 && !(own.repeatCount > 0)) a->_repeatCount = own.repeatDuration / ((own.duration > 0 ? own.duration : 0.25) * (own.autoreverses ? 2 : 1));
    a->_autoreverses = own.autoreverses;
    a->_startDelay = own.beginTime;
    a->_timeOffset = own.timeOffset;
    a->_fillsForward = [fill isEqual:kCAFillModeForwards] || [fill isEqual:kCAFillModeBoth];
    a->_fillsBackward = [fill isEqual:kCAFillModeBackwards] || [fill isEqual:kCAFillModeBoth];
    a->_removedOnCompletion = own.removedOnCompletion;
    a->_timingFunction = own.timingFunction ? [SCNTimingFunction functionWithCAMediaTimingFunction:own.timingFunction] : nil;
    a->_blendInDuration = own.fadeInDuration;
    a->_blendOutDuration = own.fadeOutDuration;
    a->_usesSceneTimeBase = own.usesSceneTimeBase;
    a->_animationEvents = own.animationEvents;
    if ([own isKindOfClass:CAPropertyAnimation.class]) {
        CAPropertyAnimation *p = (CAPropertyAnimation *)own;
        a->_keyPath = p.keyPath;
        a->_additive = p.additive;
        a->_cumulative = p.cumulative;
    }
    return a;
}
- (CAAnimation *)_finchValues { return _values; }
- (CAAnimation *)_finchCAAnimation
{
    CAAnimation *a = [_values copy] ?: [CABasicAnimation animation];
    a.duration = _duration;
    a.repeatCount = (float)_repeatCount;
    a.repeatDuration = 0;
    a.autoreverses = _autoreverses;
    a.beginTime = _startDelay;
    a.timeOffset = _timeOffset;
    a.fillMode = _fillsForward ? _fillsBackward ? kCAFillModeBoth : kCAFillModeForwards : _fillsBackward ? kCAFillModeBackwards : kCAFillModeRemoved;
    a.removedOnCompletion = _removedOnCompletion;
    a.timingFunction = [_timingFunction _finchFunction];
    a.fadeInDuration = _blendInDuration;
    a.fadeOutDuration = _blendOutDuration;
    a.usesSceneTimeBase = _usesSceneTimeBase;
    a.animationEvents = _animationEvents;
    if ([a isKindOfClass:CAPropertyAnimation.class]) {
        CAPropertyAnimation *p = (CAPropertyAnimation *)a;
        if (_keyPath) p.keyPath = _keyPath;
        p.additive = _additive;
        p.cumulative = _cumulative;
    }
    return a;
}
static const FSCNField animationFields[] = {
    { "duration", NULL, 'f' }, { "keyPath", NULL, 's' }, { "blendInDuration", "fadeInDuration", 'f' }, { "blendOutDuration", "fadeOutDuration", 'f' },
    { "removedOnCompletion", NULL, 'b' }, { "appliedOnCompletion", "applyOnCompletion", 'b' }, { "repeatCount", NULL, 'f' }, { "autoreverses", NULL, 'b' },
    { "startDelay", "beginTime", 'f' }, { "timeOffset", NULL, 'f' }, { "fillsForward", "fillForward", 'b' }, { "fillsBackward", "fillBackward", 'b' },
    { "usesSceneTimeBase", NULL, 'b' }, { "additive", NULL, 'b' }, { "cumulative", NULL, 'b' },
};
#define COUNT(array) (sizeof(array) / sizeof *(array))
/* The copy plays the same, but doesn't say its key path, as on macOS. */
- (id)copyWithZone:(NSZone *)zone
{
    SCNAnimation *a = [SCNAnimation new];
    FSCNCopyFields(self, a, animationFields, COUNT(animationFields));
    a->_values = [_values copy];
    if (_keyPath && [a->_values isKindOfClass:CAPropertyAnimation.class]) ((CAPropertyAnimation *)a->_values).keyPath = _keyPath;
    a->_keyPath = nil;
    a->_timingFunction = _timingFunction;
    a->_animationDidStart = _animationDidStart;
    a->_animationDidStop = _animationDidStop;
    a->_animationEvents = _animationEvents;
    return a;
}
- (NSString *)description { return [NSString stringWithFormat:@"<%@: %p, keyPath=%@ duration=%f repeatCount=%f>", self.class, self, _keyPath, _duration, _repeatCount]; }
/* What it moves the value to isn't in the archive, as on macOS: scenes keep that themselves. */
+ (BOOL)supportsSecureCoding { return YES; }
- (void)encodeWithCoder:(NSCoder *)c
{
    FSCNEncodeFields(c, self, animationFields, COUNT(animationFields));
    [c encodeObject:_timingFunction forKey:@"timingFunction"];
    if (!_keyPath) [c encodeObject:nil forKey:@"keyPath"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
    if (!(self = [super init])) return nil;
    FSCNDecodeFields(c, self, animationFields, COUNT(animationFields));
    _timingFunction = FSCNTake(c, SCNTimingFunction.class, @"timingFunction");
    return self;
}
@end

#pragma mark - Players

@implementation SCNAnimationPlayer { CGFloat _speed, _blendFactor; SCNAnimation *_animation; FSCNAnimations *_animations; }
FSCN_ANIMATABLE
- (instancetype)init
{
    if ((self = [super init])) {
        _speed = _blendFactor = 1;
        _paused = YES;
    }
    return self;
}
+ (SCNAnimationPlayer *)animationPlayerWithAnimation:(SCNAnimation *)animation
{
    SCNAnimationPlayer *p = [self new];
    p->_animation = animation;
    return p;
}
- (SCNAnimation *)animation { return _animation; }
- (void)_finchTake:(SCNAnimation *)animation { _animation = animation; }
- (CGFloat)speed { return _speed; }
- (void)setSpeed:(CGFloat)speed { FSCNWillChange(self, @"speed"); _speed = speed; }
- (CGFloat)blendFactor { return _blendFactor; }
- (void)setBlendFactor:(CGFloat)factor { FSCNWillChange(self, @"blendFactor"); _blendFactor = factor; }
- (BOOL)paused { return _paused; }
- (void)setPaused:(BOOL)paused
{
    FSCNLock();
    if (_paused != paused && _begun) _rested = YES;     /* the time until the next frame doesn't count */
    _paused = paused;
    FSCNUnlock();
}
- (void)play
{
    FSCNLock();
    if (_leaving || _ended) _begun = NO;
    _leaving = _ended = NO;
    self.paused = NO;
    FSCNUnlock();
}
- (void)stop
{
    FSCNLock();
    _begun = _leaving = _ended = NO;
    _paused = YES;
    FSCNUnlock();
}
- (void)stopWithBlendOutDuration:(NSTimeInterval)duration
{
    if (!(duration > 0)) {
        [self stop];
        return;
    }
    FSCNLock();
    if (_begun && !_paused) {
        _leaving = YES;
        _leaveDuration = duration;
        _leaveElapsed = 0;
    }
    _paused = YES;
    FSCNUnlock();
}
- (id)copyWithZone:(NSZone *)zone
{
    SCNAnimationPlayer *p = [SCNAnimationPlayer animationPlayerWithAnimation:_animation];
    p->_speed = _speed;
    p->_blendFactor = _blendFactor;
    p->_paused = _paused;
    return p;
}
- (id)_finchShownCopy { return [self copy]; }
- (NSString *)description { return [NSString stringWithFormat:@"<%@(%p) animation=%@>", self.class, self, _animation]; }
+ (BOOL)supportsSecureCoding { return YES; }
- (void)encodeWithCoder:(NSCoder *)c
{
    [c encodeBool:_paused forKey:@"paused"];
    [c encodeDouble:_speed forKey:@"speed"];
    [c encodeDouble:_blendFactor forKey:@"weight"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
    if (!(self = [self init])) return nil;
    _paused = [c decodeBoolForKey:@"paused"];
    if ([c containsValueForKey:@"speed"]) _speed = [c decodeDoubleForKey:@"speed"];
    if ([c containsValueForKey:@"weight"]) _blendFactor = [c decodeDoubleForKey:@"weight"];
    return self;
}
@end
