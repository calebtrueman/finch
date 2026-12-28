/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Fields, which push the bodies in them, and regions, which bound them. docs/design/SPRITEKIT.md
 * has the formulas; where they look odd (a custom field that turns the wrong way, a vortex that
 * divides by the mass), that is what macOS's do. */
#import "SK_Finch.h"
#include "srdnoise23.h"

#define METRE SK_POINTS_PER_METRE
static const float tiny = 0x1p-15f; /* below that, macOS takes a force or an exponent for none */

/* --- regions --- */

typedef NS_ENUM(int, Shape) { Empty, Infinite, Box, Ellipse, Path };
static NSString *const shapeNames[] = { @"empty", @"infinite", @"box", @"ellipsoidal", @"cgpath" };
typedef NS_ENUM(int, Op) { None, Union, Difference, Intersection };
static NSString *const opNames[] = { @"no-op", @"union", @"difference", @"intersection" };

/* (what an archive names; the region of a region is one of these) */
@interface PKRegion : NSObject <NSSecureCoding> {
@public
	Shape _shape;
	simd_float3 _half; /* metres */
	CGPathRef _path;   /* points */
	BOOL _inverse;
	Op _op;
	PKRegion *_a, *_b; /* with an operation: of these */
}
@end

@implementation PKRegion
+ (BOOL)supportsSecureCoding { return YES; }
- (void)dealloc { CGPathRelease(_path); }

- (BOOL)contains:(CGPoint)p
{
	BOOL in = NO;
	if (_op != None) {
		BOOL a = [_a contains:p], b = [_b contains:p];
		in = _op == Union ? a || b : _op == Difference ? a && !b : a && b;
	} else {
		float x = (float)p.x / METRE, y = (float)p.y / METRE;
		switch (_shape) {
		case Empty: break;
		case Infinite: in = YES; break;
		case Box: in = fabsf(x) <= _half.x && fabsf(y) <= _half.y; break;
		case Ellipse: in = _half.x > 0 && _half.y > 0 && (x / _half.x) * (x / _half.x) + (y / _half.y) * (y / _half.y) <= 1; break;
		case Path: in = _path && CGPathContainsPoint(_path, NULL, p, false); break;
		}
	}
	return in != _inverse;
}

/* macOS's keys hold two plain shapes and an operation; one made of others is under keys of Finch's. */
- (void)encodeWithCoder:(NSCoder *)c
{
	PKRegion *a = _op == None ? self : _a, *b = _op == None ? nil : _b;
	[c encodeObject:shapeNames[a->_shape] forKey:@"_type"];
	[c encodeObject:shapeNames[b ? b->_shape : Empty] forKey:@"_type2"];
	[c encodeObject:opNames[_op] forKey:@"_op"];
	[c encodeBool:_inverse forKey:@"_isexclusive"];
	NSArray *keys = @[ @"_halfx", @"_halfy", @"_halfz" ];
	for (int i = 0; i < 3; i++) {
		[c encodeFloat:a->_half[i] forKey:keys[i]];
		[c encodeFloat:b ? b->_half[i] : 0 forKey:[keys[i] stringByAppendingString:@"2"]];
	}
	if (a->_path) SKEncodePathAs(c, @"_cgpath", a->_path, (double)(1 / METRE));
	if (b && b->_path) SKEncodePathAs(c, @"_cgpath2", b->_path, (double)(1 / METRE));
	if (b && (_a->_op != None || _b->_op != None || _a->_inverse || _b->_inverse)) {
		[c encodeObject:_a forKey:@"FinchA"];
		[c encodeObject:_b forKey:@"FinchB"];
	}
}

static int named(NSCoder *c, NSString *key, NSString *const *names, int count)
{
	NSString *name = [c decodeObjectOfClass:NSString.class forKey:key];
	for (int i = 0; i < count; i++)
		if ([names[i] isEqual:name]) return i;
	return 0;
}

- (instancetype)initWithCoder:(NSCoder *)c
{
	if ((self = [super init])) {
		_op = named(c, @"_op", opNames, 4);
		_inverse = [c decodeBoolForKey:@"_isexclusive"];
		PKRegion *a = _op == None ? self : [PKRegion new], *b = _op == None ? nil : [PKRegion new];
		a->_shape = named(c, @"_type", shapeNames, 5);
		a->_half = simd_make_float3([c decodeFloatForKey:@"_halfx"], [c decodeFloatForKey:@"_halfy"], [c decodeFloatForKey:@"_halfz"]);
		if (a->_shape == Path) a->_path = SKDecodePathAs(c, @"_cgpath", METRE);
		if (b) {
			b->_shape = named(c, @"_type2", shapeNames, 5);
			b->_half = simd_make_float3([c decodeFloatForKey:@"_halfx2"], [c decodeFloatForKey:@"_halfy2"], [c decodeFloatForKey:@"_halfz2"]);
			if (b->_shape == Path) b->_path = SKDecodePathAs(c, @"_cgpath2", METRE);
			_a = [c decodeObjectOfClass:PKRegion.class forKey:@"FinchA"] ?: a;
			_b = [c decodeObjectOfClass:PKRegion.class forKey:@"FinchB"] ?: b;
		}
	}
	return self;
}
@end

@implementation SKRegion {
	PKRegion *_region;
}
+ (BOOL)supportsSecureCoding { return YES; }

- (instancetype)_init:(Shape)shape half:(simd_float3)half
{
	if ((self = [super init])) {
		_region = [PKRegion new];
		_region->_shape = shape;
		_region->_half = half;
	}
	return self;
}

- (instancetype)init { return [self _init:Empty half:simd_make_float3(0, 0, 0)]; }
+ (instancetype)infiniteRegion { return [[self alloc] _init:Infinite half:simd_make_float3(0, 0, 0)]; }
- (instancetype)initWithRadius:(float)radius
{
	float r = radius * (1 / METRE);
	return [self _init:Ellipse half:simd_make_float3(r, r, r)];
}
- (instancetype)initWithSize:(CGSize)size { return [self _init:Box half:simd_make_float3((float)(size.width / 2 / METRE), (float)(size.height / 2 / METRE), 0)]; }
- (instancetype)initWithPath:(CGPathRef)path
{
	if ((self = [self _init:Path half:simd_make_float3(0, 0, 0)])) _region->_path = path ? CGPathCreateCopy(path) : NULL;
	return self;
}

- (CGPathRef)path { return _region->_path; }

- (instancetype)_with:(Op)op region:(SKRegion *)other inverse:(BOOL)inverse
{
	SKRegion *r = [[self.class alloc] init];
	PKRegion *from = _region, *to = r->_region;
	if (op != None) {
		to->_op = op, to->_a = from, to->_b = other ? other->_region : [PKRegion new];
	} else {
		to->_shape = from->_shape, to->_half = from->_half, to->_path = from->_path ? CGPathRetain(from->_path) : NULL;
		to->_op = from->_op, to->_a = from->_a, to->_b = from->_b;
		to->_inverse = from->_inverse != inverse;
	}
	return r;
}

- (instancetype)inverseRegion { return [self _with:None region:nil inverse:YES]; }
- (instancetype)regionByUnionWithRegion:(SKRegion *)r { return [self _with:Union region:r inverse:NO]; }
- (instancetype)regionByDifferenceFromRegion:(SKRegion *)r { return [self _with:Difference region:r inverse:NO]; }
- (instancetype)regionByIntersectionWithRegion:(SKRegion *)r { return [self _with:Intersection region:r inverse:NO]; }
- (BOOL)containsPoint:(CGPoint)p { return [_region contains:p]; }
- (id)copyWithZone:(NSZone *)zone { return [self _with:None region:nil inverse:NO]; }

- (void)encodeWithCoder:(NSCoder *)c { [c encodeObject:_region forKey:@"_region"]; }
- (instancetype)initWithCoder:(NSCoder *)c
{
	if ((self = [super init])) _region = [c decodeObjectOfClass:PKRegion.class forKey:@"_region"] ?: [PKRegion new];
	return self;
}
@end

/* --- fields --- */

typedef NS_ENUM(int, Kind) { Drag, Vortex, Radial, Linear, Velocity, Noise, Turbulence, Spring, Electric, Magnetic, Custom };

@implementation SKFieldNode {
@package
	Kind _kind;
	SKFieldForceEvaluator _evaluator;
	float _minimum;            /* metres */
	/* where it is: a point is taken from the origin, turned if the field does that, and divided by the scale */
	simd_float2 _origin, _size;
	float _cosine, _sine, _factor;
}
@synthesize region = _region, strength = _strength, falloff = _falloff, enabled = _enabled, exclusive = _exclusive, categoryBitMask = _categoryBitMask,
	direction = _direction, smoothness = _smoothness, animationSpeed = _animationSpeed, texture = _texture;

- (instancetype)init
{
	if ((self = [super init])) {
		_strength = 1;
		_enabled = YES;
		_categoryBitMask = UINT32_MAX;
		_minimum = tiny;
		_size = simd_make_float2(1, 1);
		_cosine = _factor = 1;
	}
	return self;
}

+ (SKFieldNode *)_field:(NSString *)name
{
	SKFieldNode *f = [[NSClassFromString(name) alloc] init];
	f->_falloff = f->_kind == Radial ? 2 : f->_kind == Electric || f->_kind == Magnetic ? 1 : f->_kind == Spring ? -1 : 0;
	return f;
}

+ (SKFieldNode *)dragField { return [self _field:@"SKDragFieldNode"]; }
+ (SKFieldNode *)vortexField { return [self _field:@"SKVortexFieldNode"]; }
+ (SKFieldNode *)radialGravityField { return [self _field:@"SKRadialGravityFieldNode"]; }
+ (SKFieldNode *)springField { return [self _field:@"SKSpringFieldNode"]; }
+ (SKFieldNode *)electricField { return [self _field:@"SKElectricFieldNode"]; }
+ (SKFieldNode *)magneticField { return [self _field:@"SKMagneticFieldNode"]; }
+ (SKFieldNode *)linearGravityFieldWithVector:(vector_float3)direction
{
	SKFieldNode *f = [self _field:@"SKLinearGravityFieldNode"];
	f.direction = direction;
	return f;
}
+ (SKFieldNode *)velocityFieldWithVector:(vector_float3)direction
{
	SKFieldNode *f = [self _field:@"SKVelocityFieldNode"];
	f.direction = direction;
	return f;
}
+ (SKFieldNode *)velocityFieldWithTexture:(SKTexture *)texture
{
	SKFieldNode *f = [self _field:@"SKVelocityFieldNode"];
	f.texture = texture;
	return f;
}
+ (SKFieldNode *)noiseFieldWithSmoothness:(CGFloat)smoothness animationSpeed:(CGFloat)speed
{
	SKFieldNode *f = [self _field:@"SKNoiseFieldNode"];
	f.smoothness = (float)smoothness, f.animationSpeed = (float)speed;
	return f;
}
+ (SKFieldNode *)turbulenceFieldWithSmoothness:(CGFloat)smoothness animationSpeed:(CGFloat)speed
{
	SKFieldNode *f = [self _field:@"SKTurbulenceFieldNode"];
	f.smoothness = (float)smoothness, f.animationSpeed = (float)speed;
	return f;
}
+ (SKFieldNode *)customFieldWithEvaluationBlock:(SKFieldForceEvaluator)block
{
	SKFieldNode *f = [self _field:@"SKCustomFieldNode"];
	f->_evaluator = [block copy];
	return f;
}

- (float)minimumRadius { return _minimum * METRE; }
- (void)setMinimumRadius:(float)r { _minimum = MAX(r * (1 / METRE), tiny); }

- (void)_entered:(SKScene *)scene
{
	[scene.physicsWorld _addField:self];
	[super _entered:scene];
}
- (void)_left:(SKScene *)scene
{
	[scene.physicsWorld _removeField:self];
	[super _left:scene];
}

- (void)_place
{
	CGAffineTransform t = [self _worldTransform];
	SKVec2 s = [self _worldScale];
	float a = (float)[self _worldAngle];
	_origin = simd_make_float2((float)t.tx, (float)t.ty) * (1 / METRE);
	_size = simd_make_float2(s.x, s.y);
	_cosine = cosf(a), _sine = sinf(a);
	_factor = sqrtf(fabsf(s.x * s.y));
}

static simd_float2 turned(SKFieldNode *f, simd_float2 v) { return simd_make_float2(f->_cosine * v.x - f->_sine * v.y, f->_sine * v.x + f->_cosine * v.y); }
static simd_float2 scaled(SKFieldNode *f, simd_float2 v) { return simd_make_float2(f->_size.x != 0 ? v.x / f->_size.x : 0, f->_size.y != 0 ? v.y / f->_size.y : 0); }

static float falloff(SKFieldNode *f, float distance)
{
	return fabsf(f->_falloff) < tiny ? 1 : powf(MAX(distance, f->_minimum), -f->_falloff);
}

/* The slope of the noise at a place and a time, times the noise. */
static simd_float3 noise(SKFieldNode *f, simd_float3 at, double time)
{
	float t = (float)(time * f->_animationSpeed), frequency = 1.25f / (MAX(f->_smoothness, 0) + 1 / 12.0f) - 1;
	simd_float2 p = scaled(f, turned(f, at.xy + t - f->_origin));
	float dx = 0, dy = 0, dz = 0;
	float n = srdnoise3(frequency * p.x, frequency * p.y, frequency * (at.z + t), t, &dx, &dy, &dz);
	return simd_make_float3(dx, dy, dz) * n;
}

static simd_float3 force(SKFieldNode *f, simd_float3 at, simd_float3 v, float mass, float charge, double time)
{
	simd_float3 none = simd_make_float3(0, 0, 0);
	float strength = f->_strength * f->_factor;
	simd_float2 d = scaled(f, at.xy - f->_origin);
	float distance = simd_length(d);
	simd_float2 away = distance > 1e-5f ? d / distance : simd_make_float2(0, 0);
	switch (f->_kind) {
	case Linear:
		return simd_make_float3(turned(f, f->_direction.xy) * (strength * mass * falloff(f, distance)), 0);
	case Radial: return simd_make_float3(away * (-strength * mass * falloff(f, distance)), 0);
	case Spring: return simd_make_float3(away * (-strength * falloff(f, distance)), 0);
	case Electric: return simd_make_float3(away * (strength * charge * falloff(f, distance)), 0);
	case Vortex: return mass > 0 ? simd_make_float3(simd_make_float2(-away.y, away.x) * (strength * falloff(f, distance) / mass), 0) : none;
	/* (a body with a charge is turned; how much charge doesn't matter) */
	case Magnetic: return fabsf(strength * charge) < tiny ? none : simd_make_float3(simd_make_float2(v.y, -v.x) * (strength * falloff(f, distance)), 0);
	case Drag: {
		simd_float2 past = v.xy - turned(f, f->_direction.xy);
		return simd_make_float3(past * (-simd_length(past) * strength * falloff(f, distance)), 0);
	}
	case Noise: return fabsf(strength) < tiny ? none : noise(f, at, time) * (strength * falloff(f, distance));
	case Turbulence: return fabsf(strength) < tiny ? none : noise(f, at, time) * (strength * falloff(f, distance) * mass * simd_length_squared(v));
	case Custom:
		if (f->_evaluator == nil || fabsf(strength) < tiny) return none;
		d = scaled(f, turned(f, at.xy - f->_origin));
		return f->_evaluator(simd_make_float3(d, at.z), simd_make_float3(turned(f, v.xy), v.z), mass, charge, time);
	case Velocity: break;
	}
	return none;
}

static BOOL reaches(SKFieldNode *f, uint32_t mask, simd_float3 at)
{
	if (!f->_enabled || (f->_categoryBitMask & mask) == 0) return NO;
	if (f->_region == nil) return YES;
	simd_float2 p = scaled(f, turned(f, at.xy - f->_origin)) * METRE;
	return [f->_region containsPoint:CGPointMake(p.x, p.y)];
}

simd_float3 SKFieldsForce(NSArray<SKFieldNode *> *fields, uint32_t mask, simd_float3 at, simd_float3 v, float mass, float charge, double time, simd_float3 weight)
{
	for (SKFieldNode *f in fields)
		if (f->_exclusive && f->_kind != Velocity && reaches(f, mask, at)) return force(f, at, v, mass, charge, time);
	for (SKFieldNode *f in fields)
		if (f->_kind != Velocity && reaches(f, mask, at)) weight += force(f, at, v, mass, charge, time);
	return weight;
}

/* The velocity that the picture has, red to the right and green up. macOS looks it up by how
 * fast the body is, a metre a second for the picture's width, and not by where it is. */
static simd_float3 pictured(SKFieldNode *f, simd_float3 at, simd_float3 v)
{
	_SKPixels *p = [f->_texture _pixels];
	simd_float2 local = turned(f, v.xy);
	if (p == nil || !(simd_reduce_max(simd_abs(local)) < 1e6f)) return simd_make_float3(0, 0, 0);
	int x = (int)(local.x * p->width + p->width / 2), y = (int)(local.y * p->height + p->height / 2);
	if (x < 0 || y < 0 || x >= p->width || y >= p->height) return simd_make_float3(0, 0, 0);
	const uint8_t *c = p->data + ((size_t)y * p->width + x) * 4;
	float distance = simd_length(scaled(f, at.xy - f->_origin));
	return (simd_make_float3(c[0], c[1], c[2]) / 127 - 1) * (falloff(f, distance) * f->_strength * c[3] / 255);
}

BOOL SKFieldsVelocity(NSArray<SKFieldNode *> *fields, uint32_t mask, simd_float3 at, simd_float3 *velocity)
{
	SKFieldNode *found = nil;
	for (SKFieldNode *f in fields)
		if (f->_kind == Velocity && reaches(f, mask, at) && (found == nil || (f->_exclusive && !found->_exclusive))) found = f;
	if (found == nil) return NO;
	*velocity = found->_texture ? pictured(found, at, *velocity) : found->_direction;
	return YES;
}

/* --- coding --- */

- (void)encodeWithCoder:(NSCoder *)c
{
	[super encodeWithCoder:c];
	if (_region) [c encodeObject:_region forKey:@"_region"];
	[c encodeFloat:_strength forKey:@"_strength"];
	[c encodeFloat:_falloff forKey:@"_falloff"];
	[c encodeFloat:self.minimumRadius forKey:@"_minimumRadius"];
	[c encodeBool:_enabled forKey:@"_active"];
	[c encodeBool:_exclusive forKey:@"_exclusive"];
	[c encodeInt32:(int32_t)_categoryBitMask forKey:@"_categoryBitMask"];
	uint32_t d[3];
	for (int i = 0; i < 3; i++) d[i] = CFConvertFloatHostToSwapped(_direction[i]).v;
	[c encodeObject:[NSMutableData dataWithBytes:d length:sizeof(d)] forKey:@"_direction"];
	[c encodeFloat:_smoothness forKey:@"_smoothness"];
	[c encodeFloat:_animationSpeed forKey:@"_animationSpeed"];
	if (_texture) [c encodeObject:_texture forKey:@"_texture"];
}

- (instancetype)initWithCoder:(NSCoder *)c
{
	if ((self = [super initWithCoder:c])) {
		_region = [c decodeObjectOfClass:SKRegion.class forKey:@"_region"];
		_strength = [c decodeFloatForKey:@"_strength"];
		_falloff = [c decodeFloatForKey:@"_falloff"];
		self.minimumRadius = [c decodeFloatForKey:@"_minimumRadius"];
		_enabled = [c decodeBoolForKey:@"_active"];
		_exclusive = [c decodeBoolForKey:@"_exclusive"];
		_categoryBitMask = (uint32_t)[c decodeInt32ForKey:@"_categoryBitMask"];
		CFSwappedFloat32 d[3] = { { 0 } };
		NSData *data = [c decodeObjectOfClass:NSData.class forKey:@"_direction"];
		if (data.length == sizeof(d)) memcpy(d, data.bytes, sizeof(d));
		_direction = simd_make_float3(CFConvertFloatSwappedToHost(d[0]), CFConvertFloatSwappedToHost(d[1]), CFConvertFloatSwappedToHost(d[2]));
		_smoothness = [c decodeFloatForKey:@"_smoothness"];
		_animationSpeed = [c decodeFloatForKey:@"_animationSpeed"];
		_texture = [c decodeObjectOfClass:SKTexture.class forKey:@"_texture"];
		_size = simd_make_float2(1, 1);
		_cosine = _factor = 1;
	}
	return self;
}

- (void)_copyFrom:(SKFieldNode *)f
{
	[super _copyFrom:f];
	_region = f->_region, _strength = f->_strength, _falloff = f->_falloff, _minimum = f->_minimum;
	_enabled = f->_enabled, _exclusive = f->_exclusive, _categoryBitMask = f->_categoryBitMask, _direction = f->_direction;
	_smoothness = f->_smoothness, _animationSpeed = f->_animationSpeed, _texture = f->_texture, _evaluator = f->_evaluator;
}
@end

/* The kinds are classes, as on macOS: archives name them. */
#define FIELD(name, kind)                                                        \
	@interface name : SKFieldNode                                                \
	@end                                                                         \
	@implementation name                                                         \
	-(instancetype)init { if ((self = [super init])) _kind = kind; return self; } \
	-(instancetype)initWithCoder : (NSCoder *)c { if ((self = [super initWithCoder:c])) _kind = kind; return self; } \
	@end
FIELD(SKDragFieldNode, Drag)
FIELD(SKVortexFieldNode, Vortex)
FIELD(SKRadialGravityFieldNode, Radial)
FIELD(SKLinearGravityFieldNode, Linear)
FIELD(SKVelocityFieldNode, Velocity)
FIELD(SKNoiseFieldNode, Noise)
FIELD(SKTurbulenceFieldNode, Turbulence)
FIELD(SKSpringFieldNode, Spring)
FIELD(SKElectricFieldNode, Electric)
FIELD(SKMagneticFieldNode, Magnetic)
FIELD(SKCustomFieldNode, Custom)
