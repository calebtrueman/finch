/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * SceneKit: actions. The classes and the names of their values are those of macOS's archives. What
 * runs is a copy, which keeps where it is. Each step gives the time that has passed for the action;
 * the answer is when it ended, or infinity. What isn't here yet: scripts and sounds.
 */
#import "SCN_Finch.h"

@interface SCNAction () {
@public
    double _duration;
    SCNActionTimingMode _timingMode;
    SCNActionTimingFunction _timingFunction;
    double _speed;
    BOOL _begun;
    float _lastRatio;
}
- (void)_restart;
- (void)_begin:(SCNNode *)node;
- (void)_apply:(float)ratio node:(SCNNode *)node;
- (double)_step:(double)time node:(SCNNode *)node;
@end

/* A value is relative (by) or absolute (to). Going back from an absolute one moves nothing, as on macOS. */
@interface SCNActionMove : SCNAction { @public simd_float3 _target, _start; BOOL _isRelative, _isReversed; } @end
@interface SCNActionRotate : SCNAction { @public simd_float3 _angles, _startAngles; simd_float4 _axis; simd_quatf _to, _start; simd_float4 _startAxis; BOOL _isRelative, _isReversed, _isAxisAngle, _isUnitArc; } @end
@interface SCNActionScale : SCNAction { @public float _target; simd_float3 _start; BOOL _isRelative, _isReversed; } @end
@interface SCNActionFade : SCNAction { @public float _target, _back, _start; BOOL _isRelative; } @end
@interface SCNActionHide : SCNAction { @public BOOL _hide; } @end
@interface SCNActionWait : SCNAction { @public double _range, _own; } @end
@interface SCNActionRemove : SCNAction @end
@interface SCNActionRunBlock : SCNAction { @public void (^_block)(SCNNode *); dispatch_queue_t _queue; } @end
@interface SCNActionCustom : SCNAction { @public void (^_block)(SCNNode *, CGFloat); } @end
@interface SCNActionSequence : SCNAction { @public NSArray<SCNAction *> *_actions; NSUInteger _index; double _since; } @end
@interface SCNActionGroup : SCNAction { @public NSArray<SCNAction *> *_actions; NSMutableIndexSet *_ended; double _last; } @end
@interface SCNActionRepeat : SCNAction { @public SCNAction *_action; NSUInteger _count, _done; BOOL _forever; double _since; } @end

static double Number(NSCoder *c, NSString *key) { return [[c decodeObjectOfClass:NSNumber.class forKey:key] doubleValue]; }
static void Encode3(NSCoder *c, NSString *name, simd_float3 v)
{
    [c encodeObject:@(v.x) forKey:[name stringByAppendingString:@".x"]];
    [c encodeObject:@(v.y) forKey:[name stringByAppendingString:@".y"]];
    [c encodeObject:@(v.z) forKey:[name stringByAppendingString:@".z"]];
}
static simd_float3 Float3(SCNVector3 v) { return simd_make_float3((float)v.x, (float)v.y, (float)v.z); }
static SCNVector3 Vector3(simd_float3 v) { return SCNVector3Make(v.x, v.y, v.z); }

@implementation SCNAction
+ (BOOL)supportsSecureCoding { return YES; }
- (instancetype)init
{
    if ((self = [super init])) _speed = 1;
    return self;
}
+ (instancetype)_lasting:(double)duration
{
    SCNAction *a = [[self alloc] init];
    a->_duration = duration;
    return a;
}
- (id)copyWithZone:(NSZone *)zone
{
    SCNAction *a = [[self.class allocWithZone:zone] init];
    a->_duration = _duration;
    a->_timingMode = _timingMode;
    a->_timingFunction = _timingFunction;
    a->_speed = _speed;
    return a;
}
- (void)encodeWithCoder:(NSCoder *)c
{
    [c encodeObject:@(_duration) forKey:@"_duration"];
    [c encodeObject:@(_timingMode) forKey:@"_timingMode"];
    [c encodeObject:@(-1) forKey:@"_pausedTime"];
    for (NSString *key in @[ @"_beginTime", @"_finished", @"_isRunning" ]) [c encodeObject:@0 forKey:key];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
    if (!(self = [self init])) return nil;
    _duration = Number(c, @"_duration");
    _timingMode = (SCNActionTimingMode)Number(c, @"_timingMode");
    return self;
}
- (NSTimeInterval)duration { return _duration; }
- (void)setDuration:(NSTimeInterval)duration { _duration = duration; }
- (SCNActionTimingMode)timingMode { return _timingMode; }
- (void)setTimingMode:(SCNActionTimingMode)mode { _timingMode = mode; }
- (SCNActionTimingFunction)timingFunction { return _timingFunction; }
- (void)setTimingFunction:(SCNActionTimingFunction)function { _timingFunction = [function copy]; }
- (CGFloat)speed { return _speed; }
- (void)setSpeed:(CGFloat)speed { _speed = speed; }
- (SCNAction *)reversedAction { return [self copy]; }

/* The same, to be changed: without the easing, which macOS keeps for some only. */
- (instancetype)_plainCopy
{
    SCNAction *a = [self copy];
    a->_timingMode = SCNActionTimingModeLinear;
    a->_timingFunction = nil;
    return a;
}
- (float)_ease:(float)t
{
    switch (_timingMode) {
        case SCNActionTimingModeEaseIn: t = 2 * t * t - t * t * t; break;
        case SCNActionTimingModeEaseOut: { float u = 1 - t; t = 1 - (2 * u * u - u * u * u); break; }
        case SCNActionTimingModeEaseInEaseOut: t = 3 * t * t - 2 * t * t * t; break;
        default: break;
    }
    if (_timingFunction) t = _timingFunction(t);
    return simd_clamp(t, 0.f, 1.f);
}
- (void)_restart { _begun = NO; _lastRatio = 0; }
- (void)_begin:(SCNNode *)node { }
- (void)_apply:(float)ratio node:(SCNNode *)node { }
- (double)_length { return _duration; }
- (BOOL)_isInstant { return NO; }
- (double)_step:(double)time node:(SCNNode *)node
{
    time *= _speed;
    if (!_begun) {
        _begun = YES;
        [self _begin:node];
    }
    double length = [self _length];
    /* what takes no time happens once time has passed, but for what is done at once */
    float ratio = length > 0 ? (float)(time / length) : time > 0 || self._isInstant ? 1 : 0;
    ratio = [self _ease:simd_clamp(ratio, 0.f, 1.f)];
    [self _apply:ratio node:node];
    _lastRatio = ratio;
    if (ratio < 1) return INFINITY;
    return _speed > 0 ? MIN(time, length) / _speed : 0;
}
/* The time in an action that holds others, eased. */
- (double)_innerTime:(double)time
{
    time *= _speed;
    if ((_timingMode == SCNActionTimingModeLinear && !_timingFunction) || _duration <= 0 || time >= _duration) return time;
    return [self _ease:(float)(time / _duration)] * _duration;
}

#pragma mark - Making them

+ (SCNAction *)_move:(SCNVector3)to by:(BOOL)by duration:(double)d
{
    SCNActionMove *a = [SCNActionMove _lasting:d];
    a->_target = Float3(to);
    a->_isRelative = by;
    return a;
}
+ (SCNAction *)moveBy:(SCNVector3)delta duration:(NSTimeInterval)d { return [self _move:delta by:YES duration:d]; }
+ (SCNAction *)moveByX:(CGFloat)x y:(CGFloat)y z:(CGFloat)z duration:(NSTimeInterval)d { return [self _move:SCNVector3Make(x, y, z) by:YES duration:d]; }
+ (SCNAction *)moveTo:(SCNVector3)to duration:(NSTimeInterval)d { return [self _move:to by:NO duration:d]; }

+ (SCNAction *)_rotate:(simd_float3)angles by:(BOOL)by shortest:(BOOL)shortest duration:(double)d
{
    SCNActionRotate *a = [SCNActionRotate _lasting:d];
    a->_angles = angles;
    a->_isRelative = by;
    a->_isUnitArc = shortest;
    return a;
}
+ (SCNAction *)rotateByX:(CGFloat)x y:(CGFloat)y z:(CGFloat)z duration:(NSTimeInterval)d { return [self _rotate:Float3(SCNVector3Make(x, y, z)) by:YES shortest:NO duration:d]; }
+ (SCNAction *)rotateToX:(CGFloat)x y:(CGFloat)y z:(CGFloat)z duration:(NSTimeInterval)d { return [self _rotate:Float3(SCNVector3Make(x, y, z)) by:NO shortest:NO duration:d]; }
+ (SCNAction *)rotateToX:(CGFloat)x y:(CGFloat)y z:(CGFloat)z duration:(NSTimeInterval)d shortestUnitArc:(BOOL)s { return [self _rotate:Float3(SCNVector3Make(x, y, z)) by:NO shortest:s duration:d]; }
+ (SCNAction *)_turn:(SCNVector4)axis by:(BOOL)by duration:(double)d
{
    SCNActionRotate *a = [SCNActionRotate _lasting:d];
    a->_axis = simd_make_float4((float)axis.x, (float)axis.y, (float)axis.z, (float)axis.w);
    a->_isAxisAngle = YES;
    a->_isRelative = by;
    return a;
}
+ (SCNAction *)rotateByAngle:(CGFloat)angle aroundAxis:(SCNVector3)axis duration:(NSTimeInterval)d { return [self _turn:SCNVector4Make(axis.x, axis.y, axis.z, angle) by:YES duration:d]; }
+ (SCNAction *)rotateToAxisAngle:(SCNVector4)axis duration:(NSTimeInterval)d { return [self _turn:axis by:NO duration:d]; }

+ (SCNAction *)_scale:(double)to by:(BOOL)by duration:(double)d
{
    SCNActionScale *a = [SCNActionScale _lasting:d];
    a->_target = (float)to;
    a->_isRelative = by;
    return a;
}
+ (SCNAction *)scaleBy:(CGFloat)s duration:(NSTimeInterval)d { return [self _scale:s by:YES duration:d]; }
+ (SCNAction *)scaleTo:(CGFloat)s duration:(NSTimeInterval)d { return [self _scale:s by:NO duration:d]; }

+ (SCNAction *)_fade:(double)to back:(double)back by:(BOOL)by duration:(double)d
{
    SCNActionFade *a = [SCNActionFade _lasting:d];
    a->_target = (float)to;
    a->_back = (float)back;
    a->_isRelative = by;
    return a;
}
+ (SCNAction *)fadeInWithDuration:(NSTimeInterval)d { return [self _fade:1 back:0 by:NO duration:d]; }
+ (SCNAction *)fadeOutWithDuration:(NSTimeInterval)d { return [self _fade:0 back:1 by:NO duration:d]; }
+ (SCNAction *)fadeOpacityBy:(CGFloat)f duration:(NSTimeInterval)d { return [self _fade:f back:-f by:YES duration:d]; }
+ (SCNAction *)fadeOpacityTo:(CGFloat)o duration:(NSTimeInterval)d { return [self _fade:o back:o by:NO duration:d]; }

+ (SCNAction *)_hidden:(BOOL)hidden
{
    SCNActionHide *a = [SCNActionHide _lasting:0];
    a->_hide = hidden;
    return a;
}
+ (SCNAction *)hide { return [self _hidden:YES]; }
+ (SCNAction *)unhide { return [self _hidden:NO]; }
+ (SCNAction *)waitForDuration:(NSTimeInterval)d { return [SCNActionWait _lasting:d]; }
+ (SCNAction *)waitForDuration:(NSTimeInterval)d withRange:(NSTimeInterval)range
{
    SCNActionWait *a = [SCNActionWait _lasting:d];
    a->_range = range;
    return a;
}
+ (SCNAction *)removeFromParentNode { return [SCNActionRemove _lasting:0]; }
+ (SCNAction *)runBlock:(void (^)(SCNNode *))block { return [self _block:block queue:nil]; }
+ (SCNAction *)runBlock:(void (^)(SCNNode *))block queue:(dispatch_queue_t)queue { return [self _block:block queue:queue]; }
+ (SCNAction *)_block:(void (^)(SCNNode *))block queue:(dispatch_queue_t)queue
{
    SCNActionRunBlock *a = [SCNActionRunBlock _lasting:0];
    a->_block = [block copy];
    a->_queue = queue;
    return a;
}
+ (SCNAction *)customActionWithDuration:(NSTimeInterval)d actionBlock:(void (^)(SCNNode *, CGFloat))block
{
    SCNActionCustom *a = [SCNActionCustom _lasting:d];
    a->_block = [block copy];
    return a;
}
static NSArray *Copies(NSArray *actions) { return [[NSArray alloc] initWithArray:actions copyItems:YES]; }

+ (SCNAction *)sequence:(NSArray<SCNAction *> *)actions
{
    double d = 0;
    for (SCNAction *a in actions) d += a->_duration;
    SCNActionSequence *s = [SCNActionSequence _lasting:d];
    s->_actions = Copies(actions);
    return s;
}
+ (SCNAction *)group:(NSArray<SCNAction *> *)actions
{
    double d = 0;
    for (SCNAction *a in actions) d = MAX(d, a->_duration);
    SCNActionGroup *g = [SCNActionGroup _lasting:d];
    g->_actions = Copies(actions);
    return g;
}
+ (SCNAction *)repeatAction:(SCNAction *)action count:(NSUInteger)count
{
    SCNActionRepeat *r = [SCNActionRepeat _lasting:action->_duration * count];
    r->_action = [action copy];
    r->_count = count;
    return r;
}
+ (SCNAction *)repeatActionForever:(SCNAction *)action
{
    SCNActionRepeat *r = [SCNActionRepeat _lasting:0];
    r->_action = [action copy];
    r->_forever = YES;
    return r;
}
@end

#pragma mark - The kinds

@implementation SCNActionMove
- (id)copyWithZone:(NSZone *)z
{
    SCNActionMove *a = [super copyWithZone:z];
    a->_target = _target;
    a->_isRelative = _isRelative;
    a->_isReversed = _isReversed;
    return a;
}
- (void)encodeWithCoder:(NSCoder *)c
{
    [super encodeWithCoder:c];
    Encode3(c, @"_posTarget", _target);
    Encode3(c, @"_posTargetReversed", _isRelative ? -_target : _target);
    Encode3(c, @"_posStart", simd_make_float3(0, 0, 0));
    [c encodeObject:@(_isRelative) forKey:@"_isRelative"];
    [c encodeObject:@(_isReversed) forKey:@"_isReversed"];
    [c encodeObject:@0 forKey:@"_lastRatio"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
    if (!(self = [super initWithCoder:c])) return nil;
    _target = simd_make_float3((float)Number(c, @"_posTarget.x"), (float)Number(c, @"_posTarget.y"), (float)Number(c, @"_posTarget.z"));
    _isRelative = Number(c, @"_isRelative") != 0;
    _isReversed = Number(c, @"_isReversed") != 0;
    return self;
}
- (SCNAction *)reversedAction
{
    SCNActionMove *a = [self copy];
    if (_isRelative) a->_target = -_target;
    a->_isReversed = !_isReversed;
    return a;
}
- (void)_begin:(SCNNode *)n { _start = Float3(n.position); }
- (void)_apply:(float)t node:(SCNNode *)n
{
    if (_isRelative) n.position = Vector3(Float3(n.position) + _target * (t - _lastRatio));
    else if (!_isReversed) n.position = Vector3(_start + (_target - _start) * t);
}
@end

@implementation SCNActionRotate
- (id)copyWithZone:(NSZone *)z
{
    SCNActionRotate *a = [super copyWithZone:z];
    a->_angles = _angles;
    a->_axis = _axis;
    a->_isRelative = _isRelative;
    a->_isReversed = _isReversed;
    a->_isAxisAngle = _isAxisAngle;
    a->_isUnitArc = _isUnitArc;
    return a;
}
static simd_quatf Quaternion(simd_float3 angles)
{
    SCNNode *n = [SCNNode node];
    n.eulerAngles = Vector3(angles);
    return n.simdOrientation;
}
- (void)encodeWithCoder:(NSCoder *)c
{
    [super encodeWithCoder:c];
    FSCNEncodeFloats(c, @"_axisRot", (const float *)&_axis, 4);
    if (_isUnitArc) {
        simd_float4 q = Quaternion(_angles).vector;
        FSCNEncodeFloats(c, @"_qRot", (const float *)&q, 4);
    }
    [c encodeObject:@(_angles.x) forKey:@"_rotX"];
    [c encodeObject:@(_angles.y) forKey:@"_rotY"];
    [c encodeObject:@(_angles.z) forKey:@"_rotZ"];
    [c encodeObject:@(_isRelative) forKey:@"_isRelative"];
    [c encodeObject:@(_isReversed) forKey:@"_isReversed"];
    [c encodeObject:@(_isAxisAngle) forKey:@"_isAxisAngle"];
    [c encodeObject:@(_isUnitArc) forKey:@"_isUnitArc"];
    for (NSString *key in @[ @"_lastRotX", @"_lastRotY", @"_lastRotZ" ]) [c encodeObject:@0 forKey:key];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
    if (!(self = [super initWithCoder:c])) return nil;
    _angles = simd_make_float3((float)Number(c, @"_rotX"), (float)Number(c, @"_rotY"), (float)Number(c, @"_rotZ"));
    float axis[4];
    if (FSCNDecodeFloats(c, @"_axisRot", axis, 4)) _axis = simd_make_float4(axis[0], axis[1], axis[2], axis[3]);
    _isRelative = Number(c, @"_isRelative") != 0;
    _isReversed = Number(c, @"_isReversed") != 0;
    _isAxisAngle = Number(c, @"_isAxisAngle") != 0;
    _isUnitArc = Number(c, @"_isUnitArc") != 0;
    return self;
}
- (SCNAction *)reversedAction
{
    SCNActionRotate *a = [self copy];
    if (_isRelative) {
        a->_angles = -_angles;
        a->_axis.w = -_axis.w;
    }
    a->_isReversed = !_isReversed;
    return a;
}
static simd_quatf Turn(simd_float4 axis, float part)
{
    float length = simd_length(axis.xyz);
    return length > 0 ? simd_quaternion(axis.w * part, axis.xyz / length) : simd_quaternion(0.f, 0.f, 0.f, 1.f);
}
- (void)_begin:(SCNNode *)n
{
    _start = n.simdOrientation;
    _startAngles = n.simdEulerAngles;
    SCNVector4 r = n.rotation;
    _startAxis = simd_make_float4((float)r.x, (float)r.y, (float)r.z, (float)r.w);
    _to = Quaternion(_angles);
}
- (void)_apply:(float)t node:(SCNNode *)n
{
    if (_isRelative && _isAxisAngle) n.simdOrientation = simd_mul(Turn(_axis, t - _lastRatio), n.simdOrientation);
    else if (_isRelative) n.simdEulerAngles = n.simdEulerAngles + _angles * (t - _lastRatio);
    else if (_isReversed) return;
    else if (_isAxisAngle) n.simdOrientation = Turn(_startAxis + (_axis - _startAxis) * t, 1);
    else if (_isUnitArc) n.simdOrientation = simd_slerp(_start, _to, t);
    else n.simdEulerAngles = _startAngles + (_angles - _startAngles) * t;
}
@end

@implementation SCNActionScale
- (id)copyWithZone:(NSZone *)z
{
    SCNActionScale *a = [super copyWithZone:z];
    a->_target = _target;
    a->_isRelative = _isRelative;
    a->_isReversed = _isReversed;
    return a;
}
- (void)encodeWithCoder:(NSCoder *)c
{
    [super encodeWithCoder:c];
    [c encodeObject:@(_target) forKey:@"_scaleTarget"];
    [c encodeObject:@(_isRelative ? 1 / _target : _target) forKey:@"_scaleTargetReversed"];
    [c encodeObject:@(_isRelative) forKey:@"_isRelative"];
    [c encodeObject:@(_isReversed) forKey:@"_isReversed"];
    [c encodeObject:@0 forKey:@"_lastRatio"];
    [c encodeObject:@0 forKey:@"_deltaScale"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
    if (!(self = [super initWithCoder:c])) return nil;
    _target = (float)Number(c, @"_scaleTarget");
    _isRelative = Number(c, @"_isRelative") != 0;
    _isReversed = Number(c, @"_isReversed") != 0;
    return self;
}
- (SCNAction *)reversedAction
{
    SCNActionScale *a = [self copy];
    if (_isRelative) a->_target = 1 / _target;
    a->_isReversed = !_isReversed;
    return a;
}
- (void)_begin:(SCNNode *)n { _start = n.simdScale; }
- (void)_apply:(float)t node:(SCNNode *)n
{
    if (_isRelative) n.simdScale = n.simdScale + _start * ((_target - 1) * (t - _lastRatio));
    else if (!_isReversed) n.simdScale = simd_make_float3(1, 1, 1) * (_start.x + (_target - _start.x) * t);      /* the same in all directions, from the start on */
}
@end

/* (macOS's way back takes no time) */
@implementation SCNActionFade
- (id)copyWithZone:(NSZone *)z
{
    SCNActionFade *a = [super copyWithZone:z];
    a->_target = _target;
    a->_back = _back;
    a->_isRelative = _isRelative;
    return a;
}
- (void)encodeWithCoder:(NSCoder *)c
{
    [super encodeWithCoder:c];
    [c encodeObject:@(_target) forKey:@"_opacityTarget"];
    [c encodeObject:@(_back) forKey:@"_opacityTargetReversed"];
    [c encodeObject:@(_isRelative) forKey:@"_isRelative"];
    [c encodeObject:@0 forKey:@"_lastOpacity"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
    if (!(self = [super initWithCoder:c])) return nil;
    _target = (float)Number(c, @"_opacityTarget");
    _back = (float)Number(c, @"_opacityTargetReversed");
    _isRelative = Number(c, @"_isRelative") != 0;
    return self;
}
- (SCNAction *)reversedAction
{
    SCNActionFade *a = [self _plainCopy];
    a->_target = _back;
    a->_back = _target;
    a->_duration = 0;
    return a;
}
- (void)_begin:(SCNNode *)n { _start = (float)n.opacity; }
- (void)_apply:(float)t node:(SCNNode *)n { n.opacity = _isRelative ? n.opacity + _target * (t - _lastRatio) : _start + (_target - _start) * t; }
@end

@implementation SCNActionHide
- (id)copyWithZone:(NSZone *)z
{
    SCNActionHide *a = [super copyWithZone:z];
    a->_hide = _hide;
    return a;
}
- (void)encodeWithCoder:(NSCoder *)c
{
    [super encodeWithCoder:c];
    [c encodeBool:_hide forKey:@"_hide"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
    if ((self = [super initWithCoder:c])) _hide = [c decodeBoolForKey:@"_hide"];
    return self;
}
- (SCNAction *)reversedAction
{
    SCNActionHide *a = [self _plainCopy];
    a->_hide = !_hide;
    return a;
}
- (BOOL)_isInstant { return YES; }
- (void)_apply:(float)t node:(SCNNode *)n { n.hidden = _hide; }
@end

@implementation SCNActionWait
- (id)copyWithZone:(NSZone *)z
{
    SCNActionWait *a = [super copyWithZone:z];
    a->_range = _range;
    return a;
}
- (SCNAction *)reversedAction { return [self _plainCopy]; }
- (void)_begin:(SCNNode *)n { _own = MAX(0, _duration + (_range != 0 ? _range * (arc4random_uniform(1u << 24) / (double)(1u << 24) - 0.5) : 0)); }
- (double)_length { return _own; }
@end

@implementation SCNActionRemove
- (void)encodeWithCoder:(NSCoder *)c
{
    [super encodeWithCoder:c];
    [c encodeObject:@0 forKey:@"_hasFired"];
}
- (BOOL)_isInstant { return YES; }
- (void)_apply:(float)t node:(SCNNode *)n { [n removeFromParentNode]; }
@end

@implementation SCNActionRunBlock
- (id)copyWithZone:(NSZone *)z
{
    SCNActionRunBlock *a = [super copyWithZone:z];
    a->_block = _block;
    a->_queue = _queue;
    return a;
}
- (void)encodeWithCoder:(NSCoder *)c
{
    NSLog(@"SCNAction: the block of an action isn't archived");
    [super encodeWithCoder:c];
}
- (BOOL)_isInstant { return YES; }
- (void)_apply:(float)t node:(SCNNode *)n
{
    void (^block)(SCNNode *) = _block;
    if (!block) return;
    if (_queue) dispatch_async(_queue, ^{ block(n); });
    else block(n);
}
@end

@implementation SCNActionCustom
- (id)copyWithZone:(NSZone *)z
{
    SCNActionCustom *a = [super copyWithZone:z];
    a->_block = _block;
    return a;
}
- (void)encodeWithCoder:(NSCoder *)c
{
    NSLog(@"SCNAction: the block of a custom action isn't archived");
    [super encodeWithCoder:c];
}
- (SCNAction *)reversedAction { return [self _plainCopy]; }
- (void)_apply:(float)t node:(SCNNode *)n { if (_block) _block(n, t * _duration); }
@end

static NSArray *Decoded(NSCoder *c)
{
    NSArray *actions = [c decodeObjectOfClasses:[NSSet setWithObjects:NSArray.class, SCNAction.class, nil] forKey:@"_actions"];
    if (![actions isKindOfClass:NSArray.class]) return @[];
    for (id a in actions) if (![a isKindOfClass:SCNAction.class]) return @[];
    return actions;
}
static NSArray *Reversed(NSArray<SCNAction *> *actions, BOOL order)
{
    NSMutableArray *all = [NSMutableArray new];
    for (SCNAction *a in order ? actions.reverseObjectEnumerator : actions.objectEnumerator) [all addObject:a.reversedAction];
    return all;
}

@implementation SCNActionSequence
- (id)copyWithZone:(NSZone *)z
{
    SCNActionSequence *a = [super copyWithZone:z];
    a->_actions = Copies(_actions);
    return a;
}
- (void)encodeWithCoder:(NSCoder *)c
{
    [super encodeWithCoder:c];
    [c encodeObject:_actions forKey:@"_actions"];
    [c encodeObject:@0 forKey:@"_mycaction->_animIndex"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
    if ((self = [super initWithCoder:c])) _actions = Decoded(c);
    return self;
}
- (SCNAction *)reversedAction { return [SCNAction sequence:Reversed(_actions, YES)]; }
- (void)_restart
{
    [super _restart];
    _index = 0;
    _since = 0;
    for (SCNAction *a in _actions) [a _restart];
}
- (double)_step:(double)time node:(SCNNode *)n
{
    if (!_actions.count && time <= 0) return INFINITY;
    double inner = [self _innerTime:time];
    while (_index < _actions.count) {
        double end = [_actions[_index] _step:MAX(0, inner - _since) node:n];
        if (!isfinite(end)) return INFINITY;
        _since += end;
        _index++;
    }
    return _speed > 0 ? MIN(time, _since / _speed) : 0;
}
@end

@implementation SCNActionGroup
- (id)copyWithZone:(NSZone *)z
{
    SCNActionGroup *a = [super copyWithZone:z];
    a->_actions = Copies(_actions);
    return a;
}
- (void)encodeWithCoder:(NSCoder *)c
{
    [super encodeWithCoder:c];
    [c encodeObject:_actions forKey:@"_actions"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
    if ((self = [super initWithCoder:c])) _actions = Decoded(c);
    return self;
}
- (SCNAction *)reversedAction { return [SCNAction group:Reversed(_actions, NO)]; }
- (void)_restart
{
    [super _restart];
    _ended = nil;
    _last = 0;
    for (SCNAction *a in _actions) [a _restart];
}
- (double)_step:(double)time node:(SCNNode *)n
{
    if (!_actions.count && time <= 0) return INFINITY;
    if (!_ended) _ended = [NSMutableIndexSet indexSet];
    double inner = [self _innerTime:time];
    for (NSUInteger i = 0; i < _actions.count; i++) {
        if ([_ended containsIndex:i]) continue;
        double end = [_actions[i] _step:inner node:n];
        if (!isfinite(end)) continue;
        [_ended addIndex:i];
        _last = MAX(_last, end);
    }
    if (_ended.count < _actions.count) return INFINITY;
    return _speed > 0 ? MIN(time, _last / _speed) : 0;
}
@end

@implementation SCNActionRepeat
- (id)copyWithZone:(NSZone *)z
{
    SCNActionRepeat *a = [super copyWithZone:z];
    a->_action = [_action copy];
    a->_count = _count;
    a->_forever = _forever;
    return a;
}
- (void)encodeWithCoder:(NSCoder *)c
{
    [super encodeWithCoder:c];
    [c encodeObject:_action forKey:@"_repeatedAction"];
    [c encodeObject:@(_forever) forKey:@"_forever"];
    [c encodeObject:@(_count) forKey:@"_timesToRepeat"];
    [c encodeObject:@0 forKey:@"_timesRepeated"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
    if (!(self = [super initWithCoder:c])) return nil;
    _action = [c decodeObjectOfClass:SCNAction.class forKey:@"_repeatedAction"];
    _forever = Number(c, @"_forever") != 0;
    _count = [[c decodeObjectOfClass:NSNumber.class forKey:@"_timesToRepeat"] unsignedIntegerValue];
    return self;
}
- (SCNAction *)reversedAction
{
    SCNAction *back = _action.reversedAction;
    return _forever ? [SCNAction repeatActionForever:back] : [SCNAction repeatAction:back count:_count];
}
- (void)_restart
{
    [super _restart];
    _done = 0;
    _since = 0;
    [_action _restart];
}
- (double)_step:(double)time node:(SCNNode *)n
{
    double inner = [self _innerTime:time];
    while (_action && (_forever || _done < _count)) {
        double end = [_action _step:MAX(0, inner - _since) node:n];
        if (!isfinite(end)) return INFINITY;
        _since += end;
        _done++;
        [_action _restart];
        if (end <= 0) {     /* what takes no time is done once a frame */
            _since = inner;
            return !_forever && _done >= _count ? inner : INFINITY;
        }
    }
    return _speed > 0 ? MIN(time, _since / _speed) : 0;
}
@end

#pragma mark - What runs on a node

@interface FSCNRunning : NSObject {
@public
    SCNAction *action;
    NSString *key;
    void (^completion)(void);
    double start, last;             /* when it began, less the pauses, and the last frame */
    BOOL begun, removed;
}
@end
@implementation FSCNRunning
@end

@implementation FSCNActions { NSMutableArray<FSCNRunning *> *_running; }
- (instancetype)init
{
    if ((self = [super init])) _running = [NSMutableArray new];
    return self;
}
- (void)run:(SCNAction *)action key:(NSString *)key completion:(void (^)(void))block
{
    if (!action) return;
    FSCNRunning *r = [FSCNRunning new];
    r->action = [action copy];
    r->key = [key copy] ?: NSUUID.UUID.UUIDString;      /* every one has a key, as on macOS */
    r->completion = [block copy];
    FSCNLock();
    if (key) [self removeKey:key];
    [_running addObject:r];
    FSCNUnlock();
}
- (NSUInteger)count { return _running.count; }
- (SCNAction *)actionForKey:(NSString *)key
{
    FSCNLock();
    SCNAction *found = nil;
    for (FSCNRunning *r in _running) if ([r->key isEqualToString:key]) found = r->action;
    FSCNUnlock();
    return found;
}
- (void)removeKey:(NSString *)key
{
    FSCNLock();
    for (FSCNRunning *r in [_running copy])
        if (!key || [r->key isEqualToString:key]) {
            r->removed = YES;
            [_running removeObjectIdenticalTo:r];
        }
    FSCNUnlock();
}
- (NSArray<NSString *> *)keys
{
    NSMutableArray *keys = [NSMutableArray new];
    FSCNLock();
    for (FSCNRunning *r in _running) [keys addObject:r->key];
    FSCNUnlock();
    return keys;
}
- (void)updateNode:(SCNNode *)node time:(double)time paused:(BOOL)paused
{
    for (FSCNRunning *r in [_running copy]) {
        if (r->removed) continue;
        if (!r->begun) r->start = r->last = time;
        if (paused) r->start += time - r->last;
        r->last = time;
        if (paused) continue;
        r->begun = YES;
        if (!isfinite([r->action _step:time - r->start node:node]) || r->removed) continue;
        [_running removeObjectIdenticalTo:r];
        if (r->completion) r->completion();
    }
}
@end
