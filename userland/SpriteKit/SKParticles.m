/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Values that change over time, and the emitters of particles that use them. docs/design/SPRITEKIT.md
 * has the steps of the simulation; what looks odd in them is what macOS's does. */
#import "SK_Finch.h"

/* --- keyframes --- */

@implementation SKKeyframeSequence {
	NSMutableArray *_values;
	NSMutableArray<NSNumber *> *_times;
	/* the same as numbers, made when they are needed: four for a colour, else one */
	NSMutableData *_plain;
	int _parts;
}
@synthesize interpolationMode = _interpolationMode, repeatMode = _repeatMode;

+ (BOOL)supportsSecureCoding { return YES; }

- (instancetype)initWithKeyframeValues:(NSArray *)values times:(NSArray<NSNumber *> *)times
{
	if (values.count != times.count) [NSException raise:NSInvalidArgumentException format:@"'values' and 'times'  arrays must have equal counts"];
	if ((self = [super init])) {
		_values = [NSMutableArray arrayWithArray:values ?: @[]];
		_times = [NSMutableArray arrayWithArray:times ?: @[]];
		_interpolationMode = SKInterpolationModeLinear;
		_repeatMode = SKRepeatModeClamp;
	}
	return self;
}
- (instancetype)initWithCapacity:(NSUInteger)count { return [self initWithKeyframeValues:@[] times:@[]]; }
- (instancetype)init { return [self initWithKeyframeValues:@[] times:@[]]; }

- (void)encodeWithCoder:(NSCoder *)c
{
	[c encodeObject:_values forKey:@"_values"];
	[c encodeObject:_times forKey:@"_times"];
	[c encodeInteger:_interpolationMode forKey:@"_interpolationMode"];
	[c encodeInteger:_repeatMode forKey:@"_repeatMode"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
	NSArray *values = [c decodeObjectOfClasses:[NSSet setWithObjects:NSArray.class, NSNumber.class, NSColor.class, nil] forKey:@"_values"];
	NSArray *times = [c decodeObjectOfClasses:[NSSet setWithObjects:NSArray.class, NSNumber.class, nil] forKey:@"_times"];
	if (values.count != times.count) return nil;
	for (id t in times)
		if (![t isKindOfClass:NSNumber.class]) return nil;
	if ((self = [super init])) {
		_values = [NSMutableArray arrayWithArray:values ?: @[]];
		_times = [NSMutableArray arrayWithArray:times ?: @[]];
		_interpolationMode = [c decodeIntegerForKey:@"_interpolationMode"];
		_repeatMode = [c decodeIntegerForKey:@"_repeatMode"];
	}
	return self;
}
/* (as macOS's, without the modes) */
- (id)copyWithZone:(NSZone *)zone { return [[self.class allocWithZone:zone] initWithKeyframeValues:_values times:_times]; }

- (NSUInteger)count { return _values.count; }
- (void)addKeyframeValue:(id)value time:(CGFloat)time
{
	if (value == nil) return;
	_plain = nil;
	[_values addObject:value];
	[_times addObject:@(time)];
}
- (void)removeLastKeyframe
{
	_plain = nil;
	[_values removeLastObject];
	[_times removeLastObject];
}
- (void)removeKeyframeAtIndex:(NSUInteger)i
{
	_plain = nil;
	[_values removeObjectAtIndex:i];
	[_times removeObjectAtIndex:i];
}
- (void)setKeyframeValue:(id)value forIndex:(NSUInteger)i { _plain = nil, _values[i] = value; }
- (void)setKeyframeTime:(CGFloat)time forIndex:(NSUInteger)i { _plain = nil, _times[i] = @(time); }
- (void)setKeyframeValue:(id)value time:(CGFloat)time forIndex:(NSUInteger)i
{
	[self setKeyframeValue:value forIndex:i];
	[self setKeyframeTime:time forIndex:i];
}
- (id)getKeyframeValueForIndex:(NSUInteger)i { return _values[i]; }
- (CGFloat)getKeyframeTimeForIndex:(NSUInteger)i { return _times[i].doubleValue; }

/* Each keyframe: its time, then its parts. */
- (void)_makePlain
{
	NSUInteger n = _values.count;
	_parts = 0;
	Class kind = [_values.firstObject isKindOfClass:NSColor.class] ? NSColor.class : NSNumber.class;
	for (id v in _values)
		if (![v isKindOfClass:kind]) {
			NSLog(@"SKKeyframeSequence values must be either all SKColors or all NSNumbers");
			_plain = [NSMutableData data];
			return;
		}
	_parts = kind == NSColor.class ? 4 : 1;
	_plain = [NSMutableData dataWithLength:n * (1 + _parts) * sizeof(float)];
	float *p = _plain.mutableBytes;
	for (NSUInteger i = 0; i < n; i++) {
		*p++ = _times[i].floatValue;
		if (_parts == 1) {
			*p++ = [_values[i] floatValue];
		} else {
			SKRGBA c = SKRGBAFromColor(_values[i]);
			*p++ = c.r, *p++ = c.g, *p++ = c.b, *p++ = c.a;
		}
	}
}

- (int)_sample:(float)time into:(float[4])out
{
	if (_plain == nil) [self _makePlain];
	NSInteger n = (NSInteger)_values.count, step = 1 + _parts;
	if (_parts == 0 || n == 0) return 0;
	const float *k = _plain.bytes;
	float last = k[(n - 1) * step];
	if (_repeatMode == SKRepeatModeLoop && last > 0) time -= last * floorf(time / last);
	NSInteger i = 0;
	while (i < n && k[i * step] <= time) i++;
	if (i == 0 || i == n) {
		memcpy(out, k + (i ? n - 1 : 0) * step + 1, (size_t)_parts * sizeof(float));
		return _parts;
	}
	const float *a = k + (i - 1) * step, *b = a + step;
	float length = b[0] - a[0], t = length > 0 ? (time - a[0]) / length : 0;
	for (int j = 1; j <= _parts; j++) {
		float v = a[j];
		if (_interpolationMode == SKInterpolationModeSpline) {
			/* the slope at a keyframe leans to its nearer neighbour; there is none at the ends */
			float m = 0, w = 0;
			if (i > 1) {
				float before = a[0] - a[-step], share = before + length > 0 ? before / (before + length) : 0;
				m = (1 - share) * (a[j] - a[j - step]) + share * (b[j] - a[j]);
			}
			if (i + 1 < n) {
				float after = b[step] - b[0], share = length + after > 0 ? length / (length + after) : 0;
				w = (1 - share) * (b[j] - a[j]) + share * (b[j + step] - b[j]);
			}
			float t2 = t * t, t3 = t2 * t;
			v = (2 * t3 - 3 * t2 + 1) * a[j] + (t3 - 2 * t2 + t) * m + (3 * t2 - 2 * t3) * b[j] + (t3 - t2) * w;
		} else if (_interpolationMode != SKInterpolationModeStep) {
			v += (b[j] - a[j]) * t;
		}
		out[j - 1] = v;
	}
	return _parts;
}

- (id)sampleAtTime:(CGFloat)time
{
	float v[4];
	int parts = [self _sample:(float)time into:v];
	return parts == 0 ? nil : parts == 1 ? @(v[0]) : SKColorFromRGBA((SKRGBA){ v[0], v[1], v[2], v[3] });
}
@end

/* --- emitters --- */

typedef struct {
	double birth, death;
	simd_float2 place, speed;
	simd_float4 color;
	simd_float2 size;
	float scale, rotation, alpha, blend;
} Particle;

/* A start with what is random about it, and how it changes in a second. */
typedef struct { float start, range, speed; } Varying;

@implementation SKEmitterNode {
	Particle *_particles;
	NSUInteger _count, _capacity, _emitted;
	double _now, _next, _seen, _fieldTime; /* _seen is the scene's time; the others are the emitter's own */
	simd_float2 _before[2];                /* where particles began in the last two frames, the newer second */
	int _known;                            /* of them */
	simd_float2 _start, _startRange, _acceleration, _size;
	Varying _speedAway, _angle, _life, _turn, _growth, _opacity, _mix, _depth, _red, _green, _blue, _clear;
	float _birthRate;
	NSUInteger _limit;
	SKNode *__weak _target;
}
@dynamic shader, attributeValues;
@synthesize particleTexture = _particleTexture, particleBlendMode = _particleBlendMode, particleColorSequence = _colorSequence, particleColorBlendFactorSequence = _mixSequence,
	particleScaleSequence = _scaleSequence, particleAlphaSequence = _alphaSequence, particleAction = _particleAction, fieldBitMask = _fieldBitMask, particleRenderOrder = _particleRenderOrder;

- (void)_defaults
{
	_growth.start = _opacity.start = 1;
	_angle.start = (float)M_PI_2;
	_red.start = _green.start = _blue.start = 1;
	_next = INFINITY;
	_seen = NAN;
}
- (instancetype)init
{
	if ((self = [super init])) [self _defaults];
	return self;
}
- (void)dealloc { free(_particles); }

/* --- settings --- */

#define NUMBER(getter, setter, where)                                                                                                                                                                                                      \
	-(CGFloat)getter { return where; }                                                                                                                                                                                                 \
	-(void)setter : (CGFloat)v { where = (float)v; }
NUMBER(particleColorRedRange, setParticleColorRedRange, _red.range)
NUMBER(particleColorGreenRange, setParticleColorGreenRange, _green.range)
NUMBER(particleColorBlueRange, setParticleColorBlueRange, _blue.range)
NUMBER(particleColorAlphaRange, setParticleColorAlphaRange, _clear.range)
NUMBER(particleColorRedSpeed, setParticleColorRedSpeed, _red.speed)
NUMBER(particleColorGreenSpeed, setParticleColorGreenSpeed, _green.speed)
NUMBER(particleColorBlueSpeed, setParticleColorBlueSpeed, _blue.speed)
NUMBER(particleColorAlphaSpeed, setParticleColorAlphaSpeed, _clear.speed)
NUMBER(particleColorBlendFactor, setParticleColorBlendFactor, _mix.start)
NUMBER(particleColorBlendFactorRange, setParticleColorBlendFactorRange, _mix.range)
NUMBER(particleColorBlendFactorSpeed, setParticleColorBlendFactorSpeed, _mix.speed)
NUMBER(particleSpeed, setParticleSpeed, _speedAway.start)
NUMBER(particleSpeedRange, setParticleSpeedRange, _speedAway.range)
NUMBER(emissionAngle, setEmissionAngle, _angle.start)
NUMBER(emissionAngleRange, setEmissionAngleRange, _angle.range)
NUMBER(xAcceleration, setXAcceleration, _acceleration.x)
NUMBER(yAcceleration, setYAcceleration, _acceleration.y)
NUMBER(particleLifetime, setParticleLifetime, _life.start)
NUMBER(particleLifetimeRange, setParticleLifetimeRange, _life.range)
NUMBER(particleRotation, setParticleRotation, _turn.start)
NUMBER(particleRotationRange, setParticleRotationRange, _turn.range)
NUMBER(particleRotationSpeed, setParticleRotationSpeed, _turn.speed)
NUMBER(particleScale, setParticleScale, _growth.start)
NUMBER(particleScaleRange, setParticleScaleRange, _growth.range)
NUMBER(particleScaleSpeed, setParticleScaleSpeed, _growth.speed)
NUMBER(particleAlpha, setParticleAlpha, _opacity.start)
NUMBER(particleAlphaRange, setParticleAlphaRange, _opacity.range)
NUMBER(particleAlphaSpeed, setParticleAlphaSpeed, _opacity.speed)
NUMBER(particleZPosition, setParticleZPosition, _depth.start)
NUMBER(particleZPositionRange, setParticleZPositionRange, _depth.range)
NUMBER(particleZPositionSpeed, setParticleZPositionSpeed, _depth.speed)

- (NSColor *)particleColor { return SKColorFromRGBA((SKRGBA){ _red.start, _green.start, _blue.start, _clear.start }); }
- (void)setParticleColor:(NSColor *)color
{
	SKRGBA c = SKRGBAFromColor(color);
	_red.start = c.r, _green.start = c.g, _blue.start = c.b, _clear.start = c.a;
}
- (CGPoint)particlePosition { return CGPointMake(_start.x, _start.y); }
- (void)setParticlePosition:(CGPoint)p { _start = simd_make_float2(p.x, p.y); }
- (CGVector)particlePositionRange { return CGVectorMake(_startRange.x, _startRange.y); }
- (void)setParticlePositionRange:(CGVector)v { _startRange = simd_make_float2(v.dx, v.dy); }
- (CGSize)particleSize { return CGSizeMake(_size.x, _size.y); }
- (void)setParticleSize:(CGSize)s { _size = simd_make_float2(s.width, s.height); }
- (NSUInteger)numParticlesToEmit { return _limit; }
- (void)setNumParticlesToEmit:(NSUInteger)n { _limit = n; }

- (CGFloat)particleBirthRate { return _birthRate; }
- (void)setParticleBirthRate:(CGFloat)rate
{
	float old = _birthRate;
	_birthRate = rate > 0 ? fminf((float)rate, FLT_MAX) : 0;
	if (_birthRate <= 0) _next = INFINITY;
	else if (_next == INFINITY || old <= 0) _next = _now;
	else _next += 1 / (double)_birthRate - 1 / (double)old;
}

- (SKNode *)targetNode { return _target; }
- (void)setTargetNode:(SKNode *)target
{
	SKNode *old = _target;
	if (old == target) return;
	if (old) [old->_emitters removeObject:self];
	_target = target;
	_known = 0;
	if (target == nil) return;
	if (target->_emitters == nil) target->_emitters = [NSHashTable weakObjectsHashTable];
	[target->_emitters addObject:self];
}

/* --- simulation --- */

/* Times that are the same but for what adding them up makes of them. */
static const double instant = 1e-9;

/* (as macOS's: rand(), and none taken for a range that is as good as nothing) */
static float varied(float middle, float range)
{
	if (fabsf(range) < 0x1p-63f) return middle;
	float low = middle - range * 0.5f, high = middle + range * 0.5f;
	return low + (float)rand() / 0x1p31f * (high - low);
}

/* From the emitter to where its particles are: itself or its target. */
- (CGAffineTransform)_toTarget
{
	SKNode *target = _target;
	if (target == nil || target == self) return CGAffineTransformIdentity;
	return CGAffineTransformConcat([self _worldTransform], CGAffineTransformInvert([target _worldTransform]));
}

/* Particles from one on: `since` is how long, or less than 0 for since they were born. */
- (void)_move:(NSUInteger)from by:(double)since
{
	NSArray<SKFieldNode *> *fields = _fieldBitMask ? [self.scene.physicsWorld _fields] : nil;
	for (SKFieldNode *f in fields) [f _place];
	CGAffineTransform world = fields.count ? [_target ?: self _worldTransform] : CGAffineTransformIdentity;
	for (NSUInteger i = from; i < _count; i++) {
		Particle *p = _particles + i;
		float dt = (float)(since < 0 ? _now - p->birth : since), v[4];
		double life = p->death - p->birth;
		float ratio = life > 0 ? (float)((_now - p->birth) / life) : 1;
		if (since < 0) ratio = simd_clamp(ratio, 0.0f, 1.0f);
		/* (a mask, even without a field, does away with the acceleration) */
		simd_float2 a = _fieldBitMask ? simd_make_float2(0, 0) : _acceleration;
		if (fields.count) {
			CGPoint at = CGPointApplyAffineTransform(CGPointMake(p->place.x, p->place.y), world);
			simd_float3 force = SKFieldsForce(fields, _fieldBitMask, simd_make_float3(at.x, at.y, 0) / SK_POINTS_PER_METRE, simd_make_float3(p->speed / SK_POINTS_PER_METRE, 0), 1, 1, _fieldTime, simd_make_float3(0, 0, 0));
			a = force.xy * SK_POINTS_PER_METRE;
		}
		p->place += p->speed * dt + a * dt * 0.5f * dt;
		p->speed += a * dt;
		p->rotation += _turn.speed * dt;
		if (_scaleSequence) p->scale = [_scaleSequence _sample:ratio into:v] ? v[0] : p->scale;
		else if (_growth.speed != 0) p->scale = fmaxf(0, p->scale + _growth.speed * dt);
		if (_alphaSequence) p->alpha = [_alphaSequence _sample:ratio into:v] ? v[0] : p->alpha;
		else p->alpha += _opacity.speed * dt;
		if (_mixSequence) p->blend = [_mixSequence _sample:ratio into:v] ? v[0] : p->blend;
		else p->blend += _mix.speed * dt;
		if (_colorSequence) p->color = [_colorSequence _sample:ratio into:v] == 4 ? simd_make_float4(v[0], v[1], v[2], v[3]) : p->color;
		else p->color += simd_make_float4(_red.speed, _green.speed, _blue.speed, _clear.speed) * dt;
	}
}

- (void)_emit:(BOOL)passed
{
	CGAffineTransform to = [self _toTarget];
	BOOL elsewhere = _target != nil && _target != self;
	CGPoint c = CGPointApplyAffineTransform(CGPointMake(_start.x, _start.y), to);
	simd_float2 here = simd_make_float2(c.x, c.y), x = simd_make_float2(to.a, to.b), y = simd_make_float2(to.c, to.d);
	NSUInteger first = _count, n = 0;
	double every = _birthRate > 0 ? 1 / (double)_birthRate : INFINITY;
	if (_now - _next > instant && _birthRate > 0) {
		double due = ceil((_now - _next - instant) / every);
		/* (a million at once are enough: the first of more are left out) */
		double room = _count < 1000000 ? 1000000 - _count : 0;
		if (due > room) _next += (due - room) * every, due = room;
		n = (NSUInteger)due;
	}
	if (_limit) n = _emitted >= _limit ? 0 : MIN(n, _limit - _emitted);
	if (n) {
		if (_count + n > _capacity) {
			NSUInteger capacity = MAX(_capacity * 2, _count + n);
			Particle *more = realloc(_particles, capacity * sizeof(Particle));
			if (more == NULL) return;
			_particles = more, _capacity = capacity;
		}
		_emitted += n;
		/* Those of a frame in which the emitter moved over its target are spread over its way. */
		simd_float2 way = here - _before[1], began = _before[1];
		BOOL spread = passed && _known > 1 && simd_length(way) > 0;
		simd_float2 size = _size;
		if (_particleTexture && size.x == 0 && size.y == 0) size = simd_make_float2(_particleTexture.size.width, _particleTexture.size.height);
		for (NSUInteger i = 0; i < n; i++) {
			Particle *p = _particles + first + i;
			p->birth = _next;
			p->death = _next + varied(_life.start, _life.range);
			_next += every;
			p->place = spread ? began + way * ((float)(i + 1) / n) : here;
			float angle = varied(_angle.start, _angle.range), speed = varied(_speedAway.start, _speedAway.range);
			p->speed = simd_make_float2(cosf(angle), sinf(angle)) * speed;
			if (elsewhere) {
				float dx = varied(0, _startRange.x), dy = varied(0, _startRange.y);
				p->place += x * dx + y * dy;
			} else {
				p->place.x = varied(p->place.x, _startRange.x);
				p->place.y = varied(p->place.y, _startRange.y);
			}
			p->size = size;
		}
		_count += n;
		/* (in macOS's order, for the same rand() makes the same particles) */
		Particle *p = _particles + first;
		for (NSUInteger i = 0; i < n && _colorSequence == nil; i++) {
			p[i].color.x = varied(_red.start, _red.range);
			p[i].color.y = varied(_green.start, _green.range);
			p[i].color.z = varied(_blue.start, _blue.range);
			p[i].color.w = varied(_clear.start, _clear.range);
		}
		for (NSUInteger i = 0; i < n; i++) p[i].scale = _scaleSequence ? 1 : varied(_growth.start, _growth.range);
		for (NSUInteger i = 0; i < n; i++) p[i].rotation = varied(_turn.start, _turn.range);
		for (NSUInteger i = 0; i < n; i++) p[i].alpha = _alphaSequence ? 1 : varied(_opacity.start, _opacity.range);
		for (NSUInteger i = 0; i < n; i++) p[i].blend = _mixSequence ? 0 : _particleTexture ? varied(_mix.start, _mix.range) : 1;
		[self _move:first by:-1];
	}
	_before[0] = _before[1], _before[1] = here;
	_known = MIN(_known + 1, 2);
}

- (void)_runTo:(double)now
{
	double dt = now - _now;
	_now = now;
	_fieldTime += dt;
	[self _move:0 by:dt];
	[self _emit:dt > 0];
	/* A particle also ends when it has faded or shrunk to nothing, unless an action might bring it back. */
	BOOL fades = _alphaSequence == nil && _particleAction == nil && _opacity.speed < 0, shrinks = _scaleSequence == nil && _particleAction == nil && _growth.speed < 0;
	NSUInteger left = 0;
	for (NSUInteger i = 0; i < _count; i++) {
		Particle *p = _particles + i;
		if (p->death - now < instant || (fades && p->alpha <= 0) || (shrinks && p->scale <= 0)) continue;
		_particles[left++] = *p;
	}
	_count = left;
}

- (void)_update:(double)time speed:(float)speed paused:(BOOL)paused
{
	[super _update:time speed:speed paused:paused];
	double passed = isnan(_seen) ? 0 : MAX(0, time - _seen);
	_seen = time;
	/* (the speed of a node doesn't change its particles') */
	if (!paused && !_paused) [self _runTo:_now + passed];
}

- (void)_entered:(SKScene *)scene
{
	[super _entered:scene];
	_seen = [scene _time];
}

/* What there is grows older, and there are new ones for the time. */
- (void)advanceSimulationTime:(NSTimeInterval)seconds
{
	double next = _next, now = _now, by = (float)seconds;
	for (NSUInteger i = 0; i < _count; i++) _particles[i].birth -= by, _particles[i].death -= by;
	_now -= by;
	_known = 0;
	_next = _birthRate > 0 ? _now + 1 / (double)_birthRate : INFINITY;
	/* (after more than a life, the first that count are those of a life ago) */
	double life = MAX(0, (double)_life.start + _life.range);
	if (by > life && _birthRate > 0) _next = now - life;
	if (!_paused) [self _runTo:now];
	_now = now;
	_next = next;
}

- (void)resetSimulation
{
	_count = _emitted = 0;
	_fieldTime = 0;
	_next = _birthRate > 0 ? _now + 1 / (double)_birthRate : INFINITY;
}

/* --- drawing --- */

- (CGRect)_covered
{
	CGRect all = CGRectNull;
	for (NSUInteger i = 0; i < _count; i++) {
		const Particle *p = _particles + i;
		simd_float2 half = p->size * (p->scale * 0.5f);
		all = CGRectUnion(all, CGRectStandardize(CGRectMake(p->place.x - half.x, p->place.y - half.y, 2 * half.x, 2 * half.y)));
	}
	return all;
}

- (CGRect)_content
{
	CGRect r = [self _covered];
	if (CGRectIsNull(r) || _target == nil || _target == self) return r;
	return CGRectApplyAffineTransform(r, CGAffineTransformInvert([self _toTarget]));
}

- (void)_addParticlesTo:(SKDrawing *)drawing transform:(CGAffineTransform)t alpha:(float)alpha z:(double)z
{
	CGRect part = _particleTexture ? _particleTexture.textureRect : CGRectZero;
	for (NSUInteger i = 0; i < _count; i++) {
		const Particle *p = _particles + i;
		float k = simd_clamp(p->blend, 0.0f, 1.0f), a = simd_clamp(p->alpha, 0.0f, 1.0f);
		simd_float4 c = p->color;
		if (_particleTexture) c = (1 - k) + c * k;
		a = simd_clamp(a * c.w, 0.0f, 1.0f);
		if ((a <= 0 && _particleBlendMode == SKBlendModeAlpha) || p->scale == 0 || p->size.x == 0 || p->size.y == 0) continue;
		SKDrawItem *item = [drawing add:SKDrawQuad z:z + _depth.start];
		double w = p->size.x * p->scale, h = p->size.y * p->scale, cosine = cosf(p->rotation), sine = sinf(p->rotation);
		CGAffineTransform unit = { w * cosine, w * sine, -h * sine, h * cosine, 0, 0 };
		unit.tx = p->place.x - (unit.a + unit.c) / 2;
		unit.ty = p->place.y - (unit.b + unit.d) / 2;
		item->transform = CGAffineTransformConcat(unit, t);
		item->texture = _particleTexture;
		item->part = part;
		item->color = (SKRGBA){ c.x, c.y, c.z, a };
		item->alpha = alpha;
		item->blend = _particleBlendMode;
	}
}

- (void)_addTo:(SKDrawing *)drawing transform:(CGAffineTransform)t alpha:(float)alpha z:(double)z
{
	if (_target == nil || _target == self) [self _addParticlesTo:drawing transform:t alpha:alpha z:z];
}

/* --- copies and archives --- */

/* (particles aren't copied) */
- (void)_copyFrom:(SKEmitterNode *)n
{
	[super _copyFrom:n];
	_start = n->_start, _startRange = n->_startRange, _acceleration = n->_acceleration, _size = n->_size;
	_speedAway = n->_speedAway, _angle = n->_angle, _life = n->_life, _turn = n->_turn, _growth = n->_growth, _opacity = n->_opacity, _mix = n->_mix, _depth = n->_depth;
	_red = n->_red, _green = n->_green, _blue = n->_blue, _clear = n->_clear;
	_limit = n->_limit;
	_particleTexture = n->_particleTexture;
	_particleBlendMode = n->_particleBlendMode;
	_particleRenderOrder = n->_particleRenderOrder;
	_fieldBitMask = n->_fieldBitMask;
	_particleAction = n->_particleAction;
	_colorSequence = n->_colorSequence, _mixSequence = n->_mixSequence, _scaleSequence = n->_scaleSequence, _alphaSequence = n->_alphaSequence;
	self.targetNode = n->_target;
	self.particleBirthRate = n->_birthRate;
}

/* The keys of macOS's, each number's place in the emitter. */
#define NUMBERS(DO)                                                                                                                                                                                                                        \
	DO(_birthRate, @"_birthrate")                                                                                                                                                                                                      \
	DO(_life.start, @"_lifetime")                                                                                                                                                                                                      \
	DO(_life.range, @"_lifetimeVariance")                                                                                                                                                                                              \
	DO(_speedAway.start, @"_startSpeed")                                                                                                                                                                                               \
	DO(_speedAway.range, @"_startSpeedVariance")                                                                                                                                                                                       \
	DO(_angle.start, @"_emissionAngle")                                                                                                                                                                                                \
	DO(_angle.range, @"_emissionAngleVariance")                                                                                                                                                                                        \
	DO(_turn.start, @"_startRotation")                                                                                                                                                                                                 \
	DO(_turn.range, @"_startRotationVariance")                                                                                                                                                                                         \
	DO(_turn.speed, @"_rotationSpeed")                                                                                                                                                                                                 \
	DO(_growth.start, @"_startScale")                                                                                                                                                                                                  \
	DO(_growth.range, @"_startScaleVariance")                                                                                                                                                                                          \
	DO(_growth.speed, @"_scaleSpeed")                                                                                                                                                                                                  \
	DO(_opacity.start, @"_startOpacity")                                                                                                                                                                                               \
	DO(_opacity.range, @"_startOpacityVariance")                                                                                                                                                                                       \
	DO(_opacity.speed, @"_opacitySpeed")                                                                                                                                                                                               \
	DO(_mix.start, @"_startColorMix")                                                                                                                                                                                                  \
	DO(_mix.range, @"_startColorBlendVariance")                                                                                                                                                                                        \
	DO(_mix.speed, @"_colorBlendSpeed")                                                                                                                                                                                                \
	DO(_depth.start, @"_startZPosition")                                                                                                                                                                                               \
	DO(_depth.range, @"_startZPositionVariance")                                                                                                                                                                                       \
	DO(_depth.speed, @"_zPositionSpeed")                                                                                                                                                                                               \
	DO(_red.start, @"_startColorR")                                                                                                                                                                                                    \
	DO(_green.start, @"_startColorG")                                                                                                                                                                                                  \
	DO(_blue.start, @"_startColorB")                                                                                                                                                                                                   \
	DO(_clear.start, @"_startColorA")                                                                                                                                                                                                  \
	DO(_red.range, @"_startColorVarianceR")                                                                                                                                                                                            \
	DO(_green.range, @"_startColorVarianceG")                                                                                                                                                                                          \
	DO(_blue.range, @"_startColorVarianceB")                                                                                                                                                                                           \
	DO(_clear.range, @"_startColorVarianceA")                                                                                                                                                                                          \
	DO(_red.speed, @"_colorSpeedR")                                                                                                                                                                                                    \
	DO(_green.speed, @"_colorSpeedG")                                                                                                                                                                                                  \
	DO(_blue.speed, @"_colorSpeedB")                                                                                                                                                                                                   \
	DO(_clear.speed, @"_colorSpeedA")

- (void)encodeWithCoder:(NSCoder *)c
{
	[super encodeWithCoder:c];
#define ENCODE(where, key) [c encodeDouble:where forKey:key];
	NUMBERS(ENCODE)
	[c encodePoint:NSMakePoint(_start.x, _start.y) forKey:@"_startPosition"];
	[c encodePoint:NSMakePoint(_startRange.x, _startRange.y) forKey:@"_startPositionVariance"];
	[c encodePoint:NSMakePoint(_acceleration.x, _acceleration.y) forKey:@"_acceleration"];
	[c encodeSize:NSMakeSize(_size.x, _size.y) forKey:@"_startSize"];
	[c encodeObject:@(_limit) forKey:@"_numParticlesToEmit"];
	[c encodeInteger:_particleBlendMode forKey:@"_particleBlendMode"];
	[c encodeInt32:(int32_t)_fieldBitMask forKey:@"_fieldBitMask"];
	[c encodeObject:_particleTexture forKey:@"_particleTexture"];
	[c encodeObject:_particleAction forKey:@"_particleAction"];
	[c encodeObject:_colorSequence forKey:@"_particleColorSequence"];
	[c encodeObject:_mixSequence forKey:@"_particleColorBlendFactorSequence"];
	[c encodeObject:_scaleSequence forKey:@"_particleScaleSequence"];
	[c encodeObject:_alphaSequence forKey:@"_particleAlphaSequence"];
	[c encodeObject:_target forKey:@"_target"];
}

- (instancetype)initWithCoder:(NSCoder *)c
{
	if ((self = [super initWithCoder:c])) {
		[self _defaults];
#define DECODE(where, key) if ([c containsValueForKey:key]) where = (float)[c decodeDoubleForKey:key];
		NUMBERS(DECODE)
		NSPoint p = [c decodePointForKey:@"_startPosition"], v = [c decodePointForKey:@"_startPositionVariance"], a = [c decodePointForKey:@"_acceleration"];
		NSSize s = [c decodeSizeForKey:@"_startSize"];
		_start = simd_make_float2(p.x, p.y), _startRange = simd_make_float2(v.x, v.y), _acceleration = simd_make_float2(a.x, a.y), _size = simd_make_float2(s.width, s.height);
		_limit = [[c decodeObjectOfClass:NSNumber.class forKey:@"_numParticlesToEmit"] unsignedIntegerValue];
		_particleBlendMode = [c decodeIntegerForKey:@"_particleBlendMode"];
		_fieldBitMask = (uint32_t)[c decodeInt64ForKey:@"_fieldBitMask"];
		_particleTexture = [c decodeObjectOfClass:SKTexture.class forKey:@"_particleTexture"];
		_particleAction = [c decodeObjectOfClass:SKAction.class forKey:@"_particleAction"];
		_colorSequence = [c decodeObjectOfClass:SKKeyframeSequence.class forKey:@"_particleColorSequence"];
		_mixSequence = [c decodeObjectOfClass:SKKeyframeSequence.class forKey:@"_particleColorBlendFactorSequence"];
		_scaleSequence = [c decodeObjectOfClass:SKKeyframeSequence.class forKey:@"_particleScaleSequence"];
		_alphaSequence = [c decodeObjectOfClass:SKKeyframeSequence.class forKey:@"_particleAlphaSequence"];
		self.targetNode = [c decodeObjectOfClass:SKNode.class forKey:@"_target"];
		float rate = _birthRate;
		_birthRate = 0;
		self.particleBirthRate = rate;
	}
	return self;
}

- (NSString *)description
{
	return [NSString stringWithFormat:@"<%@> name:'%@' particleTexture:%@ position:%@ accumulatedFrame:%@", self.class, _name, _particleTexture, SKPointText(self.position), SKRectText([self calculateAccumulatedFrame])];
}
@end
