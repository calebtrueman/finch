/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* SceneKit: constraints, what they are told. What they do to a node is in SCNConstraintSolver.m. */
#import "SCN_Finch.h"

#define VECTOR(name, setter, ivar) \
    - (SCNVector3)name { return V3(ivar); } \
    - (void)setter:(SCNVector3)v { ivar = F3(v); }
static void Encode3(NSCoder *c, NSString *key, simd_float3 v) { FSCNEncodeFloats(c, key, (const float *)&v, 3); }
static void Decode3(NSCoder *c, NSString *key, simd_float3 *v) { FSCNDecodeFloats(c, key, (float *)v, 3); }

@implementation SCNConstraint { FSCNAnimations *_animations; }
FSCN_ANIMATABLE
- (id)_finchShownCopy { return [self copy]; }
@synthesize enabled = _enabled, influenceFactor = _influenceFactor, incremental = _incremental;
- (instancetype)init
{
    if ((self = [super init])) {
        _enabled = _incremental = YES;
        _influenceFactor = 1;
    }
    return self;
}
/* The archive has everything but the blocks, and what a constraint points to is shared. */
- (id)copyWithZone:(NSZone *)zone
{
    SCNConstraint *c = [[self.class alloc] init];
    c->_enabled = _enabled;
    c->_incremental = _incremental;
    c->_influenceFactor = _influenceFactor;
    return c;
}
+ (BOOL)supportsSecureCoding { return YES; }
- (void)encodeWithCoder:(NSCoder *)c
{
    [c encodeBool:_enabled forKey:@"enabled"];
    [c encodeBool:_incremental forKey:@"incremental"];
    [c encodeDouble:_influenceFactor forKey:@"influenceFactor"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
    if (!(self = [self init])) return nil;
    if ([c containsValueForKey:@"enabled"]) _enabled = [c decodeBoolForKey:@"enabled"];
    if ([c containsValueForKey:@"incremental"]) _incremental = [c decodeBoolForKey:@"incremental"];
    if ([c containsValueForKey:@"influenceFactor"]) _influenceFactor = [c decodeDoubleForKey:@"influenceFactor"];
    return self;
}
@end

@implementation SCNLookAtConstraint { simd_float3 _offset, _front, _up; }
@synthesize target = _target, gimbalLockEnabled = _gimbalLockEnabled;
+ (instancetype)lookAtConstraintWithTarget:(SCNNode *)target
{
    SCNLookAtConstraint *c = [self new];
    c.target = target;
    return c;
}
- (instancetype)init
{
    if ((self = [super init])) {
        _front = simd_make_float3(0, 0, -1);
        _up = simd_make_float3(0, 1, 0);
    }
    return self;
}
VECTOR(targetOffset, setTargetOffset, _offset)
VECTOR(localFront, setLocalFront, _front)
VECTOR(worldUp, setWorldUp, _up)
- (id)copyWithZone:(NSZone *)zone
{
    SCNLookAtConstraint *c = [super copyWithZone:zone];
    c->_target = _target;
    c->_gimbalLockEnabled = _gimbalLockEnabled;
    c->_offset = _offset;
    c->_front = _front;
    c->_up = _up;
    return c;
}
- (void)encodeWithCoder:(NSCoder *)c
{
    [super encodeWithCoder:c];
    if (_target) [c encodeObject:_target forKey:@"target"];
    [c encodeBool:_gimbalLockEnabled forKey:@"gimbalLockEnabled"];
    Encode3(c, @"targetOffset", _offset);
    Encode3(c, @"localFront", _front);
    Encode3(c, @"upVector", _up);
}
- (instancetype)initWithCoder:(NSCoder *)c
{
    if (!(self = [super initWithCoder:c])) return nil;
    _target = [c decodeObjectOfClass:SCNNode.class forKey:@"target"];
    _gimbalLockEnabled = [c decodeBoolForKey:@"gimbalLockEnabled"];
    Decode3(c, @"targetOffset", &_offset);
    Decode3(c, @"localFront", &_front);
    Decode3(c, @"upVector", &_up);
    return self;
}
@end

@implementation SCNBillboardConstraint
@synthesize freeAxes = _freeAxes;
+ (instancetype)billboardConstraint { return [self new]; }
- (instancetype)init
{
    if ((self = [super init])) _freeAxes = SCNBillboardAxisAll;
    return self;
}
- (id)copyWithZone:(NSZone *)zone
{
    SCNBillboardConstraint *c = [super copyWithZone:zone];
    c->_freeAxes = _freeAxes;
    return c;
}
- (void)encodeWithCoder:(NSCoder *)c
{
    [super encodeWithCoder:c];
    [c encodeInteger:(NSInteger)_freeAxes forKey:@"freeAxes"];
    [c encodeBool:YES forKey:@"preserveScale"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
    if (!(self = [super initWithCoder:c])) return nil;
    if ([c containsValueForKey:@"freeAxes"]) _freeAxes = (SCNBillboardAxis)[c decodeIntegerForKey:@"freeAxes"] & SCNBillboardAxisAll;
    return self;
}
@end

@implementation SCNTransformConstraint
@synthesize _finchBlock = _block, _finchKind = _kind, _finchWorldSpace = _world;
+ (instancetype)_finchKind:(FSCNTransformKind)kind world:(BOOL)world block:(id)block
{
    SCNTransformConstraint *c = [self new];
    c->_kind = kind;
    c->_world = world;
    c->_block = [block copy];
    return c;
}
+ (instancetype)transformConstraintInWorldSpace:(BOOL)world withBlock:(SCNMatrix4 (^)(SCNNode *, SCNMatrix4))block { return [self _finchKind:FSCNWholeTransform world:world block:block]; }
+ (instancetype)positionConstraintInWorldSpace:(BOOL)world withBlock:(SCNVector3 (^)(SCNNode *, SCNVector3))block { return [self _finchKind:FSCNPosition world:world block:block]; }
+ (instancetype)orientationConstraintInWorldSpace:(BOOL)world withBlock:(SCNQuaternion (^)(SCNNode *, SCNQuaternion))block { return [self _finchKind:FSCNOrientation world:world block:block]; }
- (id)copyWithZone:(NSZone *)zone
{
    SCNTransformConstraint *c = [super copyWithZone:zone];
    c->_kind = _kind;
    c->_world = _world;
    c->_block = _block;
    return c;
}
@end

@implementation SCNIKConstraint { simd_float3 _targetPosition; NSMapTable<SCNNode *, NSNumber *> *_angles; }
@synthesize chainRootNode = _chainRootNode;
+ (instancetype)inverseKinematicsConstraintWithChainRootNode:(SCNNode *)root { return [[self alloc] initWithChainRootNode:root]; }
- (instancetype)initWithChainRootNode:(SCNNode *)root
{
    if ((self = [self init])) _chainRootNode = root;
    return self;
}
- (instancetype)init
{
    if ((self = [super init])) _angles = [NSMapTable mapTableWithKeyOptions:NSPointerFunctionsStrongMemory | NSPointerFunctionsObjectPointerPersonality valueOptions:NSPointerFunctionsStrongMemory];
    return self;
}
VECTOR(targetPosition, setTargetPosition, _targetPosition)
- (void)setMaxAllowedRotationAngle:(CGFloat)angle forJoint:(SCNNode *)node { if (node) [_angles setObject:@(angle) forKey:node]; }
- (CGFloat)maxAllowedRotationAngleForJoint:(SCNNode *)node
{
    NSNumber *angle = node ? [_angles objectForKey:node] : nil;
    return angle ? angle.doubleValue : 180;
}
- (id)copyWithZone:(NSZone *)zone
{
    SCNIKConstraint *c = [super copyWithZone:zone];
    c->_chainRootNode = _chainRootNode;
    c->_targetPosition = _targetPosition;
    c->_angles = [_angles copy];
    return c;
}
- (void)encodeWithCoder:(NSCoder *)c
{
    [super encodeWithCoder:c];
    if (_chainRootNode) [c encodeObject:_chainRootNode forKey:@"chainRootNode"];
    Encode3(c, @"ikTarget", _targetPosition);
    int i = 0;
    for (SCNNode *node in _angles) {
        [c encodeObject:node forKey:[NSString stringWithFormat:@"node%d", i]];
        [c encodeDouble:[_angles objectForKey:node].doubleValue forKey:[NSString stringWithFormat:@"angle%d", i++]];
    }
}
- (instancetype)initWithCoder:(NSCoder *)c
{
    if (!(self = [super initWithCoder:c])) return nil;
    _chainRootNode = [c decodeObjectOfClass:SCNNode.class forKey:@"chainRootNode"];
    Decode3(c, @"ikTarget", &_targetPosition);
    for (int i = 0;; i++) {
        SCNNode *node = [c decodeObjectOfClass:SCNNode.class forKey:[NSString stringWithFormat:@"node%d", i]];
        if (!node) break;
        [_angles setObject:@([c decodeDoubleForKey:[NSString stringWithFormat:@"angle%d", i]]) forKey:node];
    }
    return self;
}
@end

@implementation SCNDistanceConstraint
@synthesize target = _target, minimumDistance = _minimumDistance, maximumDistance = _maximumDistance;
+ (instancetype)distanceConstraintWithTarget:(SCNNode *)target
{
    SCNDistanceConstraint *c = [self new];
    c.target = target;
    return c;
}
- (instancetype)init
{
    if ((self = [super init])) _maximumDistance = FLT_MAX;
    return self;
}
- (id)copyWithZone:(NSZone *)zone
{
    SCNDistanceConstraint *c = [super copyWithZone:zone];
    c->_target = _target;
    c->_minimumDistance = _minimumDistance;
    c->_maximumDistance = _maximumDistance;
    return c;
}
- (void)encodeWithCoder:(NSCoder *)c
{
    [super encodeWithCoder:c];
    if (_target) [c encodeObject:_target forKey:@"target"];
    [c encodeDouble:_minimumDistance forKey:@"minimumDistance"];
    [c encodeDouble:_maximumDistance forKey:@"maximumDistance"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
    if (!(self = [super initWithCoder:c])) return nil;
    _target = [c decodeObjectOfClass:SCNNode.class forKey:@"target"];
    _minimumDistance = [c decodeDoubleForKey:@"minimumDistance"];
    if ([c containsValueForKey:@"maximumDistance"]) _maximumDistance = [c decodeDoubleForKey:@"maximumDistance"];
    return self;
}
@end

@implementation SCNReplicatorConstraint { simd_float4 _orientation; simd_float3 _position, _scale; }
@synthesize target = _target, replicatesOrientation = _replicatesOrientation, replicatesPosition = _replicatesPosition, replicatesScale = _replicatesScale;
+ (instancetype)replicatorConstraintWithTarget:(SCNNode *)target
{
    SCNReplicatorConstraint *c = [self new];
    c.target = target;
    return c;
}
- (instancetype)init
{
    if ((self = [super init])) {
        _replicatesOrientation = _replicatesPosition = _replicatesScale = YES;
        _orientation = simd_make_float4(0, 0, 0, 1);
        _scale = simd_make_float3(1, 1, 1);
    }
    return self;
}
VECTOR(positionOffset, setPositionOffset, _position)
VECTOR(scaleOffset, setScaleOffset, _scale)
- (SCNQuaternion)orientationOffset { return V4(_orientation); }
- (void)setOrientationOffset:(SCNQuaternion)q { _orientation = F4(q); }
- (id)copyWithZone:(NSZone *)zone
{
    SCNReplicatorConstraint *c = [super copyWithZone:zone];
    c->_target = _target;
    c->_replicatesOrientation = _replicatesOrientation;
    c->_replicatesPosition = _replicatesPosition;
    c->_replicatesScale = _replicatesScale;
    c->_orientation = _orientation;
    c->_position = _position;
    c->_scale = _scale;
    return c;
}
- (void)encodeWithCoder:(NSCoder *)c
{
    [super encodeWithCoder:c];
    if (_target) [c encodeObject:_target forKey:@"target"];
    [c encodeBool:_replicatesOrientation forKey:@"replicatesOrientation"];
    [c encodeBool:_replicatesPosition forKey:@"replicatesPosition"];
    [c encodeBool:_replicatesScale forKey:@"replicatesScale"];
    FSCNEncodeFloats(c, @"orientationOffset", (const float *)&_orientation, 4);
    Encode3(c, @"positionOffset", _position);
    Encode3(c, @"scaleOffset", _scale);
}
- (instancetype)initWithCoder:(NSCoder *)c
{
    if (!(self = [super initWithCoder:c])) return nil;
    _target = [c decodeObjectOfClass:SCNNode.class forKey:@"target"];
    _replicatesOrientation = [c decodeBoolForKey:@"replicatesOrientation"];
    _replicatesPosition = [c decodeBoolForKey:@"replicatesPosition"];
    _replicatesScale = [c decodeBoolForKey:@"replicatesScale"];
    FSCNDecodeFloats(c, @"orientationOffset", (float *)&_orientation, 4);
    Decode3(c, @"positionOffset", &_position);
    Decode3(c, @"scaleOffset", &_scale);
    return self;
}
@end

@implementation SCNAccelerationConstraint { NSMapTable *_motions; }
- (NSMapTable *)_finchMotions { return _motions ?: (_motions = [NSMapTable weakToStrongObjectsMapTable]); }
@synthesize maximumLinearAcceleration = _maximumLinearAcceleration, maximumLinearVelocity = _maximumLinearVelocity, decelerationDistance = _decelerationDistance, damping = _damping;
+ (instancetype)accelerationConstraint { return [self new]; }
- (instancetype)init
{
    if ((self = [super init])) {
        _maximumLinearAcceleration = _maximumLinearVelocity = FLT_MAX;
        _damping = 0.1;
    }
    return self;
}
- (id)copyWithZone:(NSZone *)zone
{
    SCNAccelerationConstraint *c = [super copyWithZone:zone];
    c->_maximumLinearAcceleration = _maximumLinearAcceleration;
    c->_maximumLinearVelocity = _maximumLinearVelocity;
    c->_decelerationDistance = _decelerationDistance;
    c->_damping = _damping;
    return c;
}
- (void)encodeWithCoder:(NSCoder *)c
{
    [super encodeWithCoder:c];
    [c encodeDouble:_maximumLinearAcceleration forKey:@"maximumLinearAcceleration"];
    [c encodeDouble:_maximumLinearVelocity forKey:@"maximumLinearVelocity"];
    [c encodeDouble:_decelerationDistance forKey:@"decelerationDistance"];
    [c encodeDouble:_damping forKey:@"damping"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
    if (!(self = [super initWithCoder:c])) return nil;
    if ([c containsValueForKey:@"maximumLinearAcceleration"]) _maximumLinearAcceleration = [c decodeDoubleForKey:@"maximumLinearAcceleration"];
    if ([c containsValueForKey:@"maximumLinearVelocity"]) _maximumLinearVelocity = [c decodeDoubleForKey:@"maximumLinearVelocity"];
    _decelerationDistance = [c decodeDoubleForKey:@"decelerationDistance"];
    if ([c containsValueForKey:@"damping"]) _damping = [c decodeDoubleForKey:@"damping"];
    return self;
}
@end

@implementation SCNSliderConstraint { simd_float3 _offset; }
@synthesize collisionCategoryBitMask = _collisionCategoryBitMask, radius = _radius;
+ (instancetype)sliderConstraint { return [self new]; }
- (instancetype)init
{
    if ((self = [super init])) _radius = 1;
    return self;
}
VECTOR(offset, setOffset, _offset)
- (id)copyWithZone:(NSZone *)zone
{
    SCNSliderConstraint *c = [super copyWithZone:zone];
    c->_collisionCategoryBitMask = _collisionCategoryBitMask;
    c->_radius = _radius;
    c->_offset = _offset;
    return c;
}
- (void)encodeWithCoder:(NSCoder *)c
{
    [super encodeWithCoder:c];
    [c encodeInteger:(NSInteger)_collisionCategoryBitMask forKey:@"collisionCategoryBitMask"];
    [c encodeDouble:_radius forKey:@"radius"];
    Encode3(c, @"offset", _offset);
}
- (instancetype)initWithCoder:(NSCoder *)c
{
    if (!(self = [super initWithCoder:c])) return nil;
    _collisionCategoryBitMask = (NSUInteger)[c decodeIntegerForKey:@"collisionCategoryBitMask"];
    if ([c containsValueForKey:@"radius"]) _radius = [c decodeDoubleForKey:@"radius"];
    Decode3(c, @"offset", &_offset);
    return self;
}
@end

@implementation SCNAvoidOccluderConstraint { __weak id<SCNAvoidOccluderConstraintDelegate> _delegate; }
@synthesize target = _target, occluderCategoryBitMask = _occluderCategoryBitMask, bias = _bias;
+ (instancetype)avoidOccluderConstraintWithTarget:(SCNNode *)target
{
    SCNAvoidOccluderConstraint *c = [self new];
    c.target = target;
    return c;
}
- (instancetype)init
{
    if ((self = [super init])) {
        _occluderCategoryBitMask = 1;
        _bias = 1e-5;
    }
    return self;
}
- (id<SCNAvoidOccluderConstraintDelegate>)delegate { return _delegate; }
- (void)setDelegate:(id<SCNAvoidOccluderConstraintDelegate>)delegate { _delegate = delegate; }
- (id)copyWithZone:(NSZone *)zone
{
    SCNAvoidOccluderConstraint *c = [super copyWithZone:zone];
    c->_target = _target;
    c->_occluderCategoryBitMask = _occluderCategoryBitMask;
    c->_bias = _bias;
    return c;
}
- (void)encodeWithCoder:(NSCoder *)c
{
    [super encodeWithCoder:c];
    if (_target) [c encodeObject:_target forKey:@"target"];
    [c encodeInteger:(NSInteger)_occluderCategoryBitMask forKey:@"categoryBitMask"];
    [c encodeDouble:_bias forKey:@"bias"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
    if (!(self = [super initWithCoder:c])) return nil;
    _target = [c decodeObjectOfClass:SCNNode.class forKey:@"target"];
    if ([c containsValueForKey:@"categoryBitMask"]) _occluderCategoryBitMask = (NSUInteger)[c decodeIntegerForKey:@"categoryBitMask"];
    if ([c containsValueForKey:@"bias"]) _bias = [c decodeDoubleForKey:@"bias"];
    return self;
}
@end
