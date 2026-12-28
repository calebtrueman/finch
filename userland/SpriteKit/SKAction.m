/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Actions. The classes and the names of their values are those in macOS's archives. An action that
 * runs is a copy, which keeps where it is. Those with names are in
 * SKFiles.m. What isn't here yet: sounds, reaching (inverse kinematics), and what works on lights
 * and audio.
 */
#import "SK_Finch.h"

/* A value is relative (by) or absolute (to). Going back from an absolute one moves nothing, as on macOS. */
@interface SKMove : SKAction { @public float _x, _y, _startX, _startY; BOOL _useX, _useY, _isRelative, _isReversed; } @end
@interface SKRotate : SKAction { @public float _angle, _start; BOOL _isRelative, _isReversed, _isUnitArc; } @end
@interface SKScale : SKAction { @public float _x, _y, _startX, _startY; BOOL _useX, _useY, _isRelative, _isReversed, _isTargetSizeBased; CGSize _targetSize; } @end
@interface SKResize : SKAction { @public float _w, _h, _startW, _startH; BOOL _useW, _useH, _isRelative, _isReversed; } @end
@interface SKFade : SKAction { @public float _target, _back, _start; BOOL _isRelative; } @end
@interface SKStrength : SKAction { @public float _target, _back, _start; BOOL _isRelative, _isReversed; } @end
@interface SKFalloff : SKAction { @public float _target, _back; BOOL _isRelative, _isReversed; } @end
@interface SKSpeed : SKAction { @public float _target, _back, _start; BOOL _isRelative, _isReversed; } @end
@interface SKHide : SKAction { @public BOOL _hiddenValue; } @end
@interface SKColorize : SKAction { @public SKRGBA _to, _from; float _mix, _fromMix; BOOL _isMixOnly; } @end
@interface SKWait : SKAction { @public double _range, _own; } @end
@interface SKRemove : SKAction @end
@interface SKAnimate : SKAction { @public NSArray<SKTexture *> *_textures; double _timePerFrame; BOOL _resize, _restore; SKTexture *_old; CGSize _oldSize; } @end
@interface SKFollowPath : SKAction { @public CGPathRef _path; BOOL _isOffset, _orient; NSData *_line; double _length; CGPoint _origin; } @end
@interface SKPerformSelector : SKAction { @public SEL _selector; id _target; } @end
@interface SKRunBlock : SKAction { @public dispatch_block_t _block; dispatch_queue_t _queue; } @end
@interface SKCustomAction : SKAction { @public void (^_block)(SKNode *, CGFloat); } @end
@interface SKRunAction : SKAction { @public SKAction *_action; NSString *_child; } @end
@interface SKSequence : SKAction { @public NSArray<SKAction *> *_actions; NSUInteger _index; double _since; } @end
@interface SKGroup : SKAction { @public NSArray<SKAction *> *_actions; NSMutableIndexSet *_ended; double _last; } @end
@interface SKRepeat : SKAction { @public SKAction *_action; NSUInteger _count, _done; BOOL _forever; double _since; } @end

static float num(NSCoder *c, NSString *key) { return [[c decodeObjectOfClass:NSNumber.class forKey:key] floatValue]; }

@implementation SKAction
+ (BOOL)supportsSecureCoding { return YES; }

- (instancetype)init
{
	if ((self = [super init])) _speed = 1;
	return self;
}

+ (instancetype)_lasting:(double)duration
{
	SKAction *a = [[self alloc] init];
	a->_duration = duration;
	return a;
}

- (id)copyWithZone:(NSZone *)zone
{
	SKAction *a = [[self.class allocWithZone:zone] init];
	a->_duration = _duration;
	a->_timingMode = _timingMode;
	a->_timingFunction = _timingFunction;
	a->_speed = _speed;
	return a;
}

- (void)encodeWithCoder:(NSCoder *)c
{
	[c encodeObject:@((float)_duration) forKey:@"_duration"];
	[c encodeObject:@(_timingMode) forKey:@"_timingMode"];
	if (_speed != 1) [c encodeObject:@(_speed) forKey:@"FinchSpeed"];
}

- (instancetype)initWithCoder:(NSCoder *)c
{
	if ((self = [self init])) {
		_duration = [[c decodeObjectOfClass:NSNumber.class forKey:@"_duration"] doubleValue];
		_timingMode = [[c decodeObjectOfClass:NSNumber.class forKey:@"_timingMode"] integerValue];
		if ([c containsValueForKey:@"FinchSpeed"]) _speed = num(c, @"FinchSpeed");
	}
	return self;
}

- (NSTimeInterval)duration { return _duration; }
- (void)setDuration:(NSTimeInterval)d { _duration = d; }
- (SKActionTimingMode)timingMode { return _timingMode; }
- (void)setTimingMode:(SKActionTimingMode)m { _timingMode = m; }
- (SKActionTimingFunction)timingFunction { return _timingFunction; }
- (void)setTimingFunction:(SKActionTimingFunction)f { _timingFunction = [f copy]; }
- (CGFloat)speed { return _speed; }
- (void)setSpeed:(CGFloat)s { _speed = s; }

- (SKAction *)reversedAction { return [self copy]; }

/* The same, to be changed: without the easing, which macOS keeps for some only. */
- (instancetype)_plainCopy
{
	SKAction *a = [self copy];
	a->_timingMode = SKActionTimingLinear;
	a->_timingFunction = nil;
	return a;
}

- (float)_ease:(float)t
{
	switch (_timingMode) {
	case SKActionTimingEaseIn: t = 2 * t * t - t * t * t; break;
	case SKActionTimingEaseOut: { float u = 1 - t; t = 1 - (2 * u * u - u * u * u); break; }
	case SKActionTimingEaseInEaseOut: t = 3 * t * t - 2 * t * t * t; break;
	default: break;
	}
	if (_timingFunction) t = _timingFunction(t);
	return t < 0 ? 0 : t > 1 ? 1 : t;
}

- (void)_restart { _begun = NO; _lastRatio = 0; }
- (void)_begin:(SKNode *)node { }
- (void)_apply:(float)ratio node:(SKNode *)node { }
- (double)_length { return _duration; }
- (BOOL)_endsSilently { return NO; }
- (NSArray<SKAction *> *)_inner { return nil; }

- (double)_step:(double)time node:(SKNode *)node
{
	time *= _speed;
	if (!_begun) {
		_begun = YES;
		[self _begin:node];
	}
	double length = [self _length];
	float ratio = length > 0 ? (float)(time / length) : 1;
	ratio = [self _ease:ratio < 0 ? 0 : ratio > 1 ? 1 : ratio];
	[self _apply:ratio node:node];
	_lastRatio = ratio;
	if (ratio < 1) return INFINITY;
	return _speed > 0 ? MIN(time, length) / _speed : 0;
}

/* The time in an action that holds others, eased. */
- (double)_innerTime:(double)time
{
	time *= _speed;
	if ((_timingMode == SKActionTimingLinear && _timingFunction == nil) || _duration <= 0 || time >= _duration) return time;
	return [self _ease:(float)(time / _duration)] * _duration;
}

/* --- making them --- */

+ (SKAction *)_move:(CGPoint)p x:(BOOL)x y:(BOOL)y by:(BOOL)by duration:(double)d
{
	SKMove *a = [SKMove _lasting:d];
	a->_x = p.x, a->_y = p.y, a->_useX = x, a->_useY = y, a->_isRelative = by;
	return a;
}
+ (SKAction *)moveBy:(CGVector)delta duration:(NSTimeInterval)d { return [self _move:CGPointMake(delta.dx, delta.dy) x:YES y:YES by:YES duration:d]; }
+ (SKAction *)moveByX:(CGFloat)x y:(CGFloat)y duration:(NSTimeInterval)d { return [self _move:CGPointMake(x, y) x:YES y:YES by:YES duration:d]; }
+ (SKAction *)moveTo:(CGPoint)p duration:(NSTimeInterval)d { return [self _move:p x:YES y:YES by:NO duration:d]; }
+ (SKAction *)moveToX:(CGFloat)x duration:(NSTimeInterval)d { return [self _move:CGPointMake(x, 0) x:YES y:NO by:NO duration:d]; }
+ (SKAction *)moveToY:(CGFloat)y duration:(NSTimeInterval)d { return [self _move:CGPointMake(0, y) x:NO y:YES by:NO duration:d]; }

+ (SKAction *)_rotate:(double)angle by:(BOOL)by shortest:(BOOL)shortest duration:(double)d
{
	SKRotate *a = [SKRotate _lasting:d];
	a->_angle = angle, a->_isRelative = by, a->_isUnitArc = shortest;
	return a;
}
+ (SKAction *)rotateByAngle:(CGFloat)r duration:(NSTimeInterval)d { return [self _rotate:r by:YES shortest:NO duration:d]; }
+ (SKAction *)rotateToAngle:(CGFloat)r duration:(NSTimeInterval)d { return [self _rotate:r by:NO shortest:NO duration:d]; }
+ (SKAction *)rotateToAngle:(CGFloat)r duration:(NSTimeInterval)d shortestUnitArc:(BOOL)s { return [self _rotate:r by:NO shortest:s duration:d]; }

+ (SKAction *)_resize:(CGSize)s w:(BOOL)w h:(BOOL)h by:(BOOL)by duration:(double)d
{
	SKResize *a = [SKResize _lasting:d];
	a->_w = s.width, a->_h = s.height, a->_useW = w, a->_useH = h, a->_isRelative = by;
	return a;
}
+ (SKAction *)resizeByWidth:(CGFloat)w height:(CGFloat)h duration:(NSTimeInterval)d { return [self _resize:CGSizeMake(w, h) w:YES h:YES by:YES duration:d]; }
+ (SKAction *)resizeToWidth:(CGFloat)w height:(CGFloat)h duration:(NSTimeInterval)d { return [self _resize:CGSizeMake(w, h) w:YES h:YES by:NO duration:d]; }
+ (SKAction *)resizeToWidth:(CGFloat)w duration:(NSTimeInterval)d { return [self _resize:CGSizeMake(w, 0) w:YES h:NO by:NO duration:d]; }
+ (SKAction *)resizeToHeight:(CGFloat)h duration:(NSTimeInterval)d { return [self _resize:CGSizeMake(0, h) w:NO h:YES by:NO duration:d]; }

+ (SKScale *)_scaleX:(double)x y:(double)y useX:(BOOL)ux useY:(BOOL)uy by:(BOOL)by duration:(double)d
{
	SKScale *a = [SKScale _lasting:d];
	a->_x = x, a->_y = y, a->_useX = ux, a->_useY = uy, a->_isRelative = by;
	return a;
}
+ (SKAction *)scaleBy:(CGFloat)s duration:(NSTimeInterval)d { return [self _scaleX:s y:s useX:YES useY:YES by:YES duration:d]; }
+ (SKAction *)scaleXBy:(CGFloat)x y:(CGFloat)y duration:(NSTimeInterval)d { return [self _scaleX:x y:y useX:YES useY:YES by:YES duration:d]; }
+ (SKAction *)scaleTo:(CGFloat)s duration:(NSTimeInterval)d { return [self _scaleX:s y:s useX:YES useY:YES by:NO duration:d]; }
+ (SKAction *)scaleXTo:(CGFloat)x y:(CGFloat)y duration:(NSTimeInterval)d { return [self _scaleX:x y:y useX:YES useY:YES by:NO duration:d]; }
+ (SKAction *)scaleXTo:(CGFloat)s duration:(NSTimeInterval)d { return [self _scaleX:s y:0 useX:YES useY:NO by:NO duration:d]; }
+ (SKAction *)scaleYTo:(CGFloat)s duration:(NSTimeInterval)d { return [self _scaleX:0 y:s useX:NO useY:YES by:NO duration:d]; }
+ (SKAction *)scaleToSize:(CGSize)size duration:(NSTimeInterval)d
{
	SKScale *a = [self _scaleX:1 y:1 useX:YES useY:YES by:NO duration:d];
	a->_isTargetSizeBased = YES;
	a->_targetSize = size;
	return a;
}

+ (SKAction *)_fade:(double)to back:(double)back by:(BOOL)by duration:(double)d
{
	SKFade *a = [SKFade _lasting:d];
	a->_target = to, a->_back = back, a->_isRelative = by;
	return a;
}
+ (SKAction *)fadeInWithDuration:(NSTimeInterval)d { return [self _fade:1 back:0 by:NO duration:d]; }
+ (SKAction *)fadeOutWithDuration:(NSTimeInterval)d { return [self _fade:0 back:1 by:NO duration:d]; }
+ (SKAction *)fadeAlphaBy:(CGFloat)f duration:(NSTimeInterval)d { return [self _fade:f back:-f by:YES duration:d]; }
+ (SKAction *)fadeAlphaTo:(CGFloat)a duration:(NSTimeInterval)d { return [self _fade:a back:a by:NO duration:d]; }

+ (SKAction *)_speed:(double)to back:(double)back by:(BOOL)by duration:(double)d
{
	SKSpeed *a = [SKSpeed _lasting:d];
	a->_target = to, a->_back = back, a->_isRelative = by;
	return a;
}
+ (SKAction *)speedBy:(CGFloat)s duration:(NSTimeInterval)d { return [self _speed:s back:1 / s by:YES duration:d]; }
+ (SKAction *)speedTo:(CGFloat)s duration:(NSTimeInterval)d { return [self _speed:s back:s by:NO duration:d]; }

+ (SKAction *)_strength:(float)to back:(float)back by:(BOOL)by duration:(double)d
{
	SKStrength *a = [SKStrength _lasting:d];
	a->_target = to, a->_back = back, a->_isRelative = by;
	return a;
}
+ (SKAction *)strengthBy:(float)s duration:(NSTimeInterval)d { return [self _strength:s back:1 / s by:YES duration:d]; }
+ (SKAction *)strengthTo:(float)s duration:(NSTimeInterval)d { return [self _strength:s back:s by:NO duration:d]; }

+ (SKAction *)_falloff:(float)to back:(float)back by:(BOOL)by duration:(double)d
{
	SKFalloff *a = [SKFalloff _lasting:d];
	a->_target = to, a->_back = back, a->_isRelative = by;
	return a;
}
+ (SKAction *)falloffBy:(float)f duration:(NSTimeInterval)d { return [self _falloff:f back:1 / f by:YES duration:d]; }
+ (SKAction *)falloffTo:(float)f duration:(NSTimeInterval)d { return [self _falloff:f back:f by:NO duration:d]; }

/* What acts on a node's body is a custom action on macOS too: it can't be archived, and its reverse
 * is itself. How far it got is the block's, so another run begins by taking the last one back, as
 * macOS's does: an impulse that is repeated comes to nothing every second time. */
+ (SKAction *)_onBody:(void (^)(SKPhysicsBody *body, double part))apply duration:(double)d
{
	__block double last = 0;
	return [self customActionWithDuration:d actionBlock:^(SKNode *node, CGFloat elapsed) {
		SKPhysicsBody *body = node.physicsBody;
		if (body == nil || !(d > 0)) return;
		apply(body, (elapsed - last) / d);
		last = elapsed;
	}];
}
/* (a force for a time is the impulse that it comes to) */
+ (SKAction *)applyForce:(CGVector)f duration:(NSTimeInterval)d { return [self applyImpulse:CGVectorMake(f.dx * d, f.dy * d) duration:d]; }
+ (SKAction *)applyForce:(CGVector)f atPoint:(CGPoint)p duration:(NSTimeInterval)d { return [self applyImpulse:CGVectorMake(f.dx * d, f.dy * d) atPoint:p duration:d]; }
+ (SKAction *)applyTorque:(CGFloat)t duration:(NSTimeInterval)d { return [self applyAngularImpulse:t * d duration:d]; }
+ (SKAction *)applyImpulse:(CGVector)i duration:(NSTimeInterval)d { return [self _onBody:^(SKPhysicsBody *b, double part) { [b applyImpulse:CGVectorMake(i.dx * part, i.dy * part)]; } duration:d]; }
+ (SKAction *)applyImpulse:(CGVector)i atPoint:(CGPoint)p duration:(NSTimeInterval)d { return [self _onBody:^(SKPhysicsBody *b, double part) { [b applyImpulse:CGVectorMake(i.dx * part, i.dy * part) atPoint:p]; } duration:d]; }
+ (SKAction *)applyAngularImpulse:(CGFloat)i duration:(NSTimeInterval)d { return [self _onBody:^(SKPhysicsBody *b, double part) { [b applyAngularImpulse:i * part]; } duration:d]; }

+ (SKAction *)_charge:(float)to by:(BOOL)by duration:(double)d
{
	__block double way = by ? to : 0, last = 0;
	return [self customActionWithDuration:d actionBlock:^(SKNode *node, CGFloat elapsed) {
		SKPhysicsBody *body = node.physicsBody;
		if (body == nil || !(d > 0)) return;
		body.charge += way * (elapsed - last) / d;
		last = elapsed;
		if (!by && elapsed == 0) way = to - body.charge;
	}];
}
+ (SKAction *)changeChargeBy:(float)q duration:(NSTimeInterval)d { return [self _charge:q by:YES duration:d]; }
+ (SKAction *)changeChargeTo:(float)q duration:(NSTimeInterval)d { return [self _charge:q by:NO duration:d]; }

+ (SKAction *)_mass:(float)to by:(BOOL)by duration:(double)d
{
	__block double way = by ? to : 0, last = 0;
	return [self customActionWithDuration:d actionBlock:^(SKNode *node, CGFloat elapsed) {
		SKPhysicsBody *body = node.physicsBody;
		if (body == nil || !(d > 0)) return;
		body.mass = MAX(body.mass + way * (elapsed - last) / d, 1e-5);
		last = elapsed;
		if (!by && elapsed == 0) way = to - body.mass;
	}];
}
+ (SKAction *)changeMassBy:(float)m duration:(NSTimeInterval)d { return [self _mass:m by:YES duration:d]; }
+ (SKAction *)changeMassTo:(float)m duration:(NSTimeInterval)d { return [self _mass:m by:NO duration:d]; }

+ (SKAction *)_hidden:(BOOL)hidden
{
	SKHide *a = [SKHide _lasting:0];
	a->_hiddenValue = hidden;
	return a;
}
+ (SKAction *)hide { return [self _hidden:YES]; }
+ (SKAction *)unhide { return [self _hidden:NO]; }

+ (SKAction *)colorizeWithColor:(NSColor *)color colorBlendFactor:(CGFloat)f duration:(NSTimeInterval)d
{
	SKColorize *a = [SKColorize _lasting:d];
	a->_to = SKRGBAFromColor(color), a->_mix = f;
	return a;
}
+ (SKAction *)colorizeWithColorBlendFactor:(CGFloat)f duration:(NSTimeInterval)d
{
	SKColorize *a = [SKColorize _lasting:d];
	a->_mix = f, a->_isMixOnly = YES;
	return a;
}

+ (SKAction *)animateWithTextures:(NSArray<SKTexture *> *)textures timePerFrame:(NSTimeInterval)sec resize:(BOOL)resize restore:(BOOL)restore
{
	SKAnimate *a = [SKAnimate _lasting:textures.count * sec];
	a->_textures = [textures copy];
	a->_timePerFrame = sec, a->_resize = resize, a->_restore = restore;
	return a;
}
+ (SKAction *)animateWithTextures:(NSArray<SKTexture *> *)textures timePerFrame:(NSTimeInterval)sec { return [self animateWithTextures:textures timePerFrame:sec resize:NO restore:NO]; }
+ (SKAction *)setTexture:(SKTexture *)texture resize:(BOOL)resize { return [self animateWithTextures:texture ? @[ texture ] : @[] timePerFrame:0 resize:resize restore:NO]; }
+ (SKAction *)setTexture:(SKTexture *)texture { return [self setTexture:texture resize:NO]; }

+ (SKAction *)followPath:(CGPathRef)path asOffset:(BOOL)offset orientToPath:(BOOL)orient duration:(NSTimeInterval)d
{
	SKFollowPath *a = [SKFollowPath _lasting:d];
	a->_path = path ? CGPathCreateCopy(path) : NULL;
	a->_isOffset = offset, a->_orient = orient;
	return a;
}
+ (SKAction *)followPath:(CGPathRef)path duration:(NSTimeInterval)d { return [self followPath:path asOffset:YES orientToPath:YES duration:d]; }
+ (SKAction *)followPath:(CGPathRef)path asOffset:(BOOL)offset orientToPath:(BOOL)orient speed:(CGFloat)speed
{
	double length = path ? [SKShapeNode shapeNodeWithPath:path].lineLength : 0;
	return [self followPath:path asOffset:offset orientToPath:orient duration:speed > 0 ? length / speed : 0];
}
+ (SKAction *)followPath:(CGPathRef)path speed:(CGFloat)speed { return [self followPath:path asOffset:YES orientToPath:YES speed:speed]; }

+ (SKAction *)waitForDuration:(NSTimeInterval)d { return [SKWait _lasting:d]; }
+ (SKAction *)waitForDuration:(NSTimeInterval)d withRange:(NSTimeInterval)range
{
	SKWait *a = [SKWait _lasting:d];
	a->_range = range;
	return a;
}
+ (SKAction *)removeFromParent { return [SKRemove _lasting:0]; }

+ (SKAction *)performSelector:(SEL)selector onTarget:(id)target
{
	SKPerformSelector *a = [SKPerformSelector _lasting:0];
	a->_selector = selector, a->_target = target;
	return a;
}
+ (SKAction *)runBlock:(dispatch_block_t)block
{
	SKRunBlock *a = [SKRunBlock _lasting:0];
	a->_block = [block copy];
	return a;
}
+ (SKAction *)runBlock:(dispatch_block_t)block queue:(dispatch_queue_t)queue
{
	SKRunBlock *a = (SKRunBlock *)[self runBlock:block];
	a->_queue = queue;
	return a;
}
+ (SKAction *)customActionWithDuration:(NSTimeInterval)d actionBlock:(void (^)(SKNode *, CGFloat))block
{
	SKCustomAction *a = [SKCustomAction _lasting:d];
	a->_block = [block copy];
	return a;
}
+ (SKAction *)runAction:(SKAction *)action onChildWithName:(NSString *)name
{
	SKRunAction *a = [SKRunAction _lasting:0];
	a->_action = [action copy], a->_child = [name copy];
	return a;
}

static NSArray *copies(NSArray *actions) { return [[NSArray alloc] initWithArray:actions copyItems:YES]; }

+ (SKAction *)sequence:(NSArray<SKAction *> *)actions
{
	double d = 0;
	for (SKAction *a in actions) d += a->_duration;
	SKSequence *s = [SKSequence _lasting:d];
	s->_actions = copies(actions);
	return s;
}
+ (SKAction *)group:(NSArray<SKAction *> *)actions
{
	double d = 0;
	for (SKAction *a in actions) d = MAX(d, a->_duration);
	SKGroup *g = [SKGroup _lasting:d];
	g->_actions = copies(actions);
	return g;
}
+ (SKAction *)repeatAction:(SKAction *)action count:(NSUInteger)count
{
	SKRepeat *r = [SKRepeat _lasting:action->_duration * count];
	r->_action = [action copy], r->_count = count;
	return r;
}
+ (SKAction *)repeatActionForever:(SKAction *)action
{
	SKRepeat *r = [SKRepeat _lasting:0];
	r->_action = [action copy], r->_forever = YES;
	return r;
}
@end

/* --- the kinds --- */

@implementation SKMove
- (id)copyWithZone:(NSZone *)z
{
	SKMove *a = [super copyWithZone:z];
	a->_x = _x, a->_y = _y, a->_useX = _useX, a->_useY = _useY, a->_isRelative = _isRelative, a->_isReversed = _isReversed;
	return a;
}
- (void)encodeWithCoder:(NSCoder *)c
{
	[super encodeWithCoder:c];
	float back = _isRelative ? -1 : 1;
	[c encodeObject:@(_x) forKey:@"_posTarget.x"];
	[c encodeObject:@(_y) forKey:@"_posTarget.y"];
	[c encodeObject:@(_x * back) forKey:@"_posTargetReversed.x"];
	[c encodeObject:@(_y * back) forKey:@"_posTargetReversed.y"];
	for (NSString *zero in @[ @"_posStart.x", @"_posStart.y", @"_lastRatio" ]) [c encodeObject:@0 forKey:zero];
	[c encodeObject:@(_useX) forKey:@"_useX"];
	[c encodeObject:@(_useY) forKey:@"_useY"];
	[c encodeObject:@(_isRelative) forKey:@"_isRelative"];
	[c encodeObject:@(_isReversed) forKey:@"_isReversed"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
	if ((self = [super initWithCoder:c])) {
		_x = num(c, @"_posTarget.x"), _y = num(c, @"_posTarget.y");
		_useX = num(c, @"_useX") != 0, _useY = num(c, @"_useY") != 0;
		_isRelative = num(c, @"_isRelative") != 0, _isReversed = num(c, @"_isReversed") != 0;
	}
	return self;
}
- (SKAction *)reversedAction
{
	SKMove *a = [self copy];
	if (_isRelative) a->_x = -_x, a->_y = -_y;
	else a->_isReversed = !_isReversed;
	return a;
}
- (void)_begin:(SKNode *)n { _startX = n->_position.x, _startY = n->_position.y; }
- (void)_apply:(float)t node:(SKNode *)n
{
	if (_isReversed) return;
	CGPoint p = n.position;
	if (_isRelative) p.x += _x * (t - _lastRatio), p.y += _y * (t - _lastRatio);
	else {
		if (_useX) p.x = _startX + (_x - _startX) * t;
		if (_useY) p.y = _startY + (_y - _startY) * t;
	}
	n.position = p;
}
@end

@implementation SKRotate
- (id)copyWithZone:(NSZone *)z
{
	SKRotate *a = [super copyWithZone:z];
	a->_angle = _angle, a->_isRelative = _isRelative, a->_isReversed = _isReversed, a->_isUnitArc = _isUnitArc;
	return a;
}
- (void)encodeWithCoder:(NSCoder *)c
{
	[super encodeWithCoder:c];
	for (NSString *zero in @[ @"_rotX", @"_rotY", @"_lastRotX", @"_lastRotY", @"_lastRotZ", @"_lastRatio", @"_useX", @"_useY" ]) [c encodeObject:@0 forKey:zero];
	[c encodeObject:@(_angle) forKey:@"_rotZ"];
	[c encodeObject:@1 forKey:@"_useZ"];
	[c encodeObject:@(_isRelative) forKey:@"_isRelative"];
	[c encodeObject:@(_isReversed) forKey:@"_isReversed"];
	[c encodeObject:@(_isUnitArc) forKey:@"_isUnitArc"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
	if ((self = [super initWithCoder:c])) {
		_angle = num(c, @"_rotZ");
		_isRelative = num(c, @"_isRelative") != 0, _isReversed = num(c, @"_isReversed") != 0, _isUnitArc = num(c, @"_isUnitArc") != 0;
	}
	return self;
}
- (SKAction *)reversedAction
{
	SKRotate *a = [self copy];
	if (_isRelative) a->_angle = -_angle;
	else a->_isReversed = !_isReversed;
	return a;
}
- (void)_begin:(SKNode *)n
{
	_start = n.zRotation;
	if (_isUnitArc && !_isRelative) _start = _angle - (float)remainder(_angle - _start, 2 * M_PI);
}
- (void)_apply:(float)t node:(SKNode *)n
{
	if (_isReversed) return;
	n.zRotation = _isRelative ? n.zRotation + _angle * (t - _lastRatio) : _start + (_angle - _start) * t;
}
@end

@implementation SKScale
- (id)copyWithZone:(NSZone *)z
{
	SKScale *a = [super copyWithZone:z];
	a->_x = _x, a->_y = _y, a->_useX = _useX, a->_useY = _useY, a->_isRelative = _isRelative, a->_isReversed = _isReversed;
	a->_isTargetSizeBased = _isTargetSizeBased, a->_targetSize = _targetSize;
	return a;
}
- (void)encodeWithCoder:(NSCoder *)c
{
	[super encodeWithCoder:c];
	[c encodeObject:@(_x) forKey:@"_scaleTargetX"];
	[c encodeObject:@(_y) forKey:@"_scaleTargetY"];
	[c encodeObject:@(_isRelative ? 1 / _x : _x) forKey:@"_scaleTargetReversedX"];
	[c encodeObject:@(_isRelative ? 1 / _y : _y) forKey:@"_scaleTargetReversedY"];
	for (NSString *zero in @[ @"_deltaScaleX", @"_deltaScaleY", @"_lastRatio" ]) [c encodeObject:@0 forKey:zero];
	[c encodeObject:@(_useX) forKey:@"_useX"];
	[c encodeObject:@(_useY) forKey:@"_useY"];
	[c encodeObject:@(_isRelative) forKey:@"_isRelative"];
	[c encodeObject:@(_isReversed) forKey:@"_isReversed"];
	[c encodeObject:@(_isTargetSizeBased) forKey:@"_isTargetSizeBased"];
	[c encodeSize:_targetSize forKey:@"_targetSize"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
	if ((self = [super initWithCoder:c])) {
		_x = num(c, @"_scaleTargetX"), _y = num(c, @"_scaleTargetY");
		_useX = num(c, @"_useX") != 0, _useY = num(c, @"_useY") != 0;
		_isRelative = num(c, @"_isRelative") != 0, _isReversed = num(c, @"_isReversed") != 0, _isTargetSizeBased = num(c, @"_isTargetSizeBased") != 0;
		if (_isTargetSizeBased) _targetSize = [c decodeSizeForKey:@"_targetSize"];
	}
	return self;
}
- (SKAction *)reversedAction
{
	SKScale *a = [self copy];
	if (_isRelative) a->_x = 1 / _x, a->_y = 1 / _y;
	else a->_isReversed = !_isReversed;
	return a;
}
- (void)_begin:(SKNode *)n
{
	_startX = n->_scale.x, _startY = n->_scale.y;
	if (_isTargetSizeBased) {
		CGSize base = [n isKindOfClass:SKSpriteNode.class] ? ((SKSpriteNode *)n)->_base : [n _content].size;
		_x = base.width > 0 && isfinite(base.width) ? _targetSize.width / base.width : _startX;
		_y = base.height > 0 && isfinite(base.height) ? _targetSize.height / base.height : _startY;
	}
}
- (void)_apply:(float)t node:(SKNode *)n
{
	if (_isReversed) return;
	if (_isRelative) {
		n.xScale = n.xScale + _startX * (_x - 1) * (t - _lastRatio);
		n.yScale = n.yScale + _startY * (_y - 1) * (t - _lastRatio);
		return;
	}
	if (_useX) n.xScale = _startX + (_x - _startX) * t;
	if (_useY) n.yScale = _startY + (_y - _startY) * t;
}
@end

@implementation SKResize
- (id)copyWithZone:(NSZone *)z
{
	SKResize *a = [super copyWithZone:z];
	a->_w = _w, a->_h = _h, a->_useW = _useW, a->_useH = _useH, a->_isRelative = _isRelative, a->_isReversed = _isReversed;
	return a;
}
- (void)encodeWithCoder:(NSCoder *)c
{
	[super encodeWithCoder:c];
	float back = _isRelative ? -1 : 1;
	[c encodeObject:@(_w) forKey:@"_sizeTarget.width"];
	[c encodeObject:@(_h) forKey:@"_sizeTarget.height"];
	[c encodeObject:@(_w * back) forKey:@"_sizeTargetReversed.width"];
	[c encodeObject:@(_h * back) forKey:@"_sizeTargetReversed.height"];
	for (NSString *zero in @[ @"_sizeResidual.width", @"_sizeResidual.height", @"_lastRatio" ]) [c encodeObject:@0 forKey:zero];
	[c encodeObject:@(_useW) forKey:@"_useW"];
	[c encodeObject:@(_useH) forKey:@"_useH"];
	[c encodeObject:@(_isRelative) forKey:@"_isRelative"];
	[c encodeObject:@(_isReversed) forKey:@"_isReversed"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
	if ((self = [super initWithCoder:c])) {
		_w = num(c, @"_sizeTarget.width"), _h = num(c, @"_sizeTarget.height");
		_useW = num(c, @"_useW") != 0, _useH = num(c, @"_useH") != 0;
		_isRelative = num(c, @"_isRelative") != 0, _isReversed = num(c, @"_isReversed") != 0;
	}
	return self;
}
- (SKAction *)reversedAction
{
	SKResize *a = [self copy];
	if (_isRelative) a->_w = -_w, a->_h = -_h;
	else a->_isReversed = !_isReversed;
	return a;
}
- (void)_begin:(SKNode *)n
{
	CGSize s = [n isKindOfClass:SKSpriteNode.class] ? ((SKSpriteNode *)n)->_base : CGSizeZero;
	_startW = s.width, _startH = s.height;
}
- (void)_apply:(float)t node:(SKNode *)n
{
	if (_isReversed || ![n isKindOfClass:SKSpriteNode.class]) return;
	CGSize s = ((SKSpriteNode *)n)->_base;
	if (_isRelative) s.width += _w * (t - _lastRatio), s.height += _h * (t - _lastRatio);
	else {
		if (_useW) s.width = _startW + (_w - _startW) * t;
		if (_useH) s.height = _startH + (_h - _startH) * t;
	}
	((SKSpriteNode *)n).size = s;
}
@end

/* (macOS's way back takes no time) */
@implementation SKFade
- (id)copyWithZone:(NSZone *)z
{
	SKFade *a = [super copyWithZone:z];
	a->_target = _target, a->_back = _back, a->_isRelative = _isRelative;
	return a;
}
- (void)encodeWithCoder:(NSCoder *)c
{
	[super encodeWithCoder:c];
	[c encodeObject:@(_target) forKey:@"_alphaTarget"];
	[c encodeObject:@(_back) forKey:@"_alphaTargetReversed"];
	[c encodeObject:@(_isRelative) forKey:@"_isRelative"];
	[c encodeObject:@0 forKey:@"_lastAlpha"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
	if ((self = [super initWithCoder:c])) _target = num(c, @"_alphaTarget"), _back = num(c, @"_alphaTargetReversed"), _isRelative = num(c, @"_isRelative") != 0;
	return self;
}
- (SKAction *)reversedAction
{
	SKFade *a = [self _plainCopy];
	a->_target = _back, a->_back = _target, a->_duration = 0;
	return a;
}
- (void)_begin:(SKNode *)n { _start = n.alpha; }
- (void)_apply:(float)t node:(SKNode *)n { n.alpha = _isRelative ? n.alpha + _target * (t - _lastRatio) : _start + (_target - _start) * t; }
@end

@implementation SKSpeed
- (id)copyWithZone:(NSZone *)z
{
	SKSpeed *a = [super copyWithZone:z];
	a->_target = _target, a->_back = _back, a->_isRelative = _isRelative, a->_isReversed = _isReversed;
	return a;
}
- (void)encodeWithCoder:(NSCoder *)c
{
	[super encodeWithCoder:c];
	[c encodeObject:@(_target) forKey:@"_speedTarget"];
	[c encodeObject:@(_back) forKey:@"_speedTargetReversed"];
	[c encodeObject:@(_isRelative) forKey:@"_isRelative"];
	[c encodeObject:@(_isReversed) forKey:@"_isReversed"];
	[c encodeObject:@0 forKey:@"_deltaSpeed"];
	[c encodeObject:@0 forKey:@"_lastRatio"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
	if ((self = [super initWithCoder:c])) _target = num(c, @"_speedTarget"), _back = num(c, @"_speedTargetReversed"), _isRelative = num(c, @"_isRelative") != 0, _isReversed = num(c, @"_isReversed") != 0;
	return self;
}
- (SKAction *)reversedAction
{
	SKSpeed *a = [self _plainCopy];
	a->_target = _back, a->_back = _target, a->_duration = 0;
	return a;
}
- (void)_begin:(SKNode *)n { _start = n.speed; }
- (void)_apply:(float)t node:(SKNode *)n { n.speed = _isRelative ? n.speed + _start * (_target - 1) * (t - _lastRatio) : _start + (_target - _start) * t; }
@end

@implementation SKStrength
- (id)copyWithZone:(NSZone *)z
{
	SKStrength *a = [super copyWithZone:z];
	a->_target = _target, a->_back = _back, a->_isRelative = _isRelative, a->_isReversed = _isReversed;
	return a;
}
- (void)encodeWithCoder:(NSCoder *)c
{
	[super encodeWithCoder:c];
	[c encodeObject:@(_target) forKey:@"_strengthTarget"];
	[c encodeObject:@(_back) forKey:@"_strengthTargetReversed"];
	[c encodeObject:@(_isRelative) forKey:@"_isRelative"];
	[c encodeObject:@(_isReversed) forKey:@"_isReversed"];
	[c encodeObject:@0 forKey:@"_deltastrength"];
	[c encodeObject:@0 forKey:@"_lastRatio"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
	if ((self = [super initWithCoder:c])) _target = num(c, @"_strengthTarget"), _back = num(c, @"_strengthTargetReversed"), _isRelative = num(c, @"_isRelative") != 0, _isReversed = num(c, @"_isReversed") != 0;
	return self;
}
- (SKAction *)reversedAction
{
	SKStrength *a = [self _plainCopy];
	a->_target = _back, a->_back = _target, a->_isReversed = !_isReversed, a->_duration = 0;
	return a;
}
- (void)_begin:(SKNode *)n { _start = [n isKindOfClass:SKFieldNode.class] ? ((SKFieldNode *)n).strength : 0; }
- (void)_apply:(float)t node:(SKNode *)n
{
	if (![n isKindOfClass:SKFieldNode.class] || (_isReversed && !_isRelative)) return;
	SKFieldNode *f = (SKFieldNode *)n;
	f.strength = _isRelative ? f.strength + _start * (_target - 1) * (t - _lastRatio) : _start + (_target - _start) * t;
}
@end

/* (on macOS a field's falloff stays as it is, whatever such an action says) */
@implementation SKFalloff
- (id)copyWithZone:(NSZone *)z
{
	SKFalloff *a = [super copyWithZone:z];
	a->_target = _target, a->_back = _back, a->_isRelative = _isRelative, a->_isReversed = _isReversed;
	return a;
}
- (void)encodeWithCoder:(NSCoder *)c
{
	[super encodeWithCoder:c];
	[c encodeObject:@(_target) forKey:@"_target"];
	[c encodeObject:@(_back) forKey:@"_targetReversed"];
	[c encodeObject:@(_isRelative) forKey:@"_isRelative"];
	[c encodeObject:@(_isReversed) forKey:@"_isReversed"];
	[c encodeObject:@0 forKey:@"_deltafalloff"];
	[c encodeObject:@0 forKey:@"_lastRatio"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
	if ((self = [super initWithCoder:c])) _target = num(c, @"_target"), _back = num(c, @"_targetReversed"), _isRelative = num(c, @"_isRelative") != 0, _isReversed = num(c, @"_isReversed") != 0;
	return self;
}
- (SKAction *)reversedAction
{
	SKFalloff *a = [self _plainCopy];
	a->_target = _back, a->_back = _target, a->_isReversed = !_isReversed, a->_duration = 0;
	return a;
}
@end

@implementation SKHide
- (id)copyWithZone:(NSZone *)z
{
	SKHide *a = [super copyWithZone:z];
	a->_hiddenValue = _hiddenValue;
	return a;
}
- (void)encodeWithCoder:(NSCoder *)c
{
	[super encodeWithCoder:c];
	[c encodeBool:_hiddenValue forKey:@"_hiddenValue"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
	if ((self = [super initWithCoder:c])) _hiddenValue = [c decodeBoolForKey:@"_hiddenValue"];
	return self;
}
- (SKAction *)reversedAction
{
	SKHide *a = [self _plainCopy];
	a->_hiddenValue = !_hiddenValue;
	return a;
}
- (void)_apply:(float)t node:(SKNode *)n { n.hidden = _hiddenValue; }
- (BOOL)_endsSilently { return YES; }
@end

@implementation SKColorize
- (id)copyWithZone:(NSZone *)z
{
	SKColorize *a = [super copyWithZone:z];
	a->_to = _to, a->_mix = _mix, a->_isMixOnly = _isMixOnly;
	return a;
}
- (void)encodeWithCoder:(NSCoder *)c
{
	[super encodeWithCoder:c];
	[c encodeObject:@(_to.r) forKey:@"_colorBlendR"];
	[c encodeObject:@(_to.g) forKey:@"_colorBlendG"];
	[c encodeObject:@(_to.b) forKey:@"_colorBlendB"];
	[c encodeObject:@(_to.a) forKey:@"_colorBlendA"];
	[c encodeObject:@(_mix) forKey:@"_colorMix"];
	[c encodeObject:@(_isMixOnly) forKey:@"_isMixOnly"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
	if ((self = [super initWithCoder:c])) {
		_to = (SKRGBA){ num(c, @"_colorBlendR"), num(c, @"_colorBlendG"), num(c, @"_colorBlendB"), num(c, @"_colorBlendA") };
		_mix = num(c, @"_colorMix"), _isMixOnly = num(c, @"_isMixOnly") != 0;
	}
	return self;
}
- (void)_begin:(SKNode *)n
{
	if ([n isKindOfClass:SKSpriteNode.class]) _from = ((SKSpriteNode *)n)->_rgba;
	else if ([n isKindOfClass:SKLabelNode.class]) _from = SKRGBAFromColor(((SKLabelNode *)n).color);
	if ([n respondsToSelector:@selector(colorBlendFactor)]) _fromMix = ((SKSpriteNode *)n).colorBlendFactor;
}
- (void)_apply:(float)t node:(SKNode *)n
{
	SKRGBA c = { _from.r + (_to.r - _from.r) * t, _from.g + (_to.g - _from.g) * t, _from.b + (_to.b - _from.b) * t, _from.a + (_to.a - _from.a) * t };
	if ([n isKindOfClass:SKSpriteNode.class]) {
		if (!_isMixOnly) [(SKSpriteNode *)n _setRGBA:c];
	} else if ([n isKindOfClass:SKLabelNode.class]) {
		if (!_isMixOnly) ((SKLabelNode *)n).color = SKColorFromRGBA(c);
	} else {
		return;
	}
	((SKSpriteNode *)n).colorBlendFactor = _fromMix + (_mix - _fromMix) * t;
}
@end

@implementation SKWait
- (id)copyWithZone:(NSZone *)z
{
	SKWait *a = [super copyWithZone:z];
	a->_range = _range;
	return a;
}
- (SKAction *)reversedAction { return [self _plainCopy]; }
- (void)_begin:(SKNode *)n { _own = MAX(0, _duration + (_range != 0 ? _range * (arc4random_uniform(1u << 24) / (double)(1u << 24) - 0.5) : 0)); }
- (double)_length { return _own; }
@end

@implementation SKRemove
- (void)_apply:(float)t node:(SKNode *)n { [n removeFromParent]; }
@end

@implementation SKAnimate
- (id)copyWithZone:(NSZone *)z
{
	SKAnimate *a = [super copyWithZone:z];
	a->_textures = _textures, a->_timePerFrame = _timePerFrame, a->_resize = _resize, a->_restore = _restore;
	return a;
}
- (void)encodeWithCoder:(NSCoder *)c
{
	[super encodeWithCoder:c];
	[c encodeObject:_textures forKey:@"_textures"];
	[c encodeObject:@(_timePerFrame) forKey:@"_timePerFrame"];
	[c encodeObject:@(_resize) forKey:@"_resize"];
	[c encodeObject:@(_restore) forKey:@"_restore"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
	if ((self = [super initWithCoder:c])) {
		_textures = [c decodeObjectOfClasses:[NSSet setWithObjects:NSArray.class, SKTexture.class, nil] forKey:@"_textures"];
		_timePerFrame = num(c, @"_timePerFrame"), _resize = num(c, @"_resize") != 0, _restore = num(c, @"_restore") != 0;
	}
	return self;
}
- (SKAction *)reversedAction
{
	SKAnimate *a = [self copy];
	a->_textures = _textures.reverseObjectEnumerator.allObjects;
	return a;
}
- (void)_begin:(SKNode *)n
{
	if (![n isKindOfClass:SKSpriteNode.class]) return;
	_old = ((SKSpriteNode *)n).texture;
	_oldSize = ((SKSpriteNode *)n)->_base;
}
- (void)_apply:(float)t node:(SKNode *)n
{
	if (![n isKindOfClass:SKSpriteNode.class] || _textures.count == 0) return;
	SKSpriteNode *s = (SKSpriteNode *)n;
	if (t >= 1 && _restore) {
		s.texture = _old;
		if (_resize) s.size = _oldSize;
		return;
	}
	SKTexture *now = _textures[MIN((NSUInteger)(t * _textures.count), _textures.count - 1)];
	if (s.texture != now) s.texture = now;
	if (_resize) s.size = now.size;
}
@end

@implementation SKFollowPath
- (void)dealloc { CGPathRelease(_path); }
- (id)copyWithZone:(NSZone *)z
{
	SKFollowPath *a = [super copyWithZone:z];
	a->_path = CGPathRetain(_path), a->_isOffset = _isOffset, a->_orient = _orient;
	return a;
}
- (void)encodeWithCoder:(NSCoder *)c
{
	[super encodeWithCoder:c];
	[c encodeObject:@(_isOffset) forKey:@"_isOffset"];
	[c encodeObject:@(_orient) forKey:@"_orient"];
	SKEncodePath(c, _path);
}
- (instancetype)initWithCoder:(NSCoder *)c
{
	if ((self = [super initWithCoder:c])) {
		_isOffset = num(c, @"_isOffset") != 0, _orient = num(c, @"_orient") != 0;
		_path = SKDecodePath(c);
	}
	return self;
}
/* The path as one line of points. */
- (void)_flatten
{
	if (_line) return;
	NSMutableData *line = [NSMutableData data];
	__block CGPoint at = CGPointZero, start = CGPointZero;
	void (^add)(CGPoint) = ^(CGPoint p) {
		if (line.length && p.x == at.x && p.y == at.y) return;
		[line appendBytes:&p length:sizeof p];
		at = p;
	};
	if (_path)
		CGPathApplyWithBlock(_path, ^(const CGPathElement *e) {
			const CGPoint *p = e->points;
			CGPoint a = at;
			switch (e->type) {
			case kCGPathElementMoveToPoint: start = p[0]; add(p[0]); break;
			case kCGPathElementAddLineToPoint: add(p[0]); break;
			case kCGPathElementCloseSubpath: add(start); break;
			case kCGPathElementAddQuadCurveToPoint:
				for (int i = 1; i <= 256; i++) {
					double t = i / 256.0, u = 1 - t;
					add(CGPointMake(u * u * a.x + 2 * u * t * p[0].x + t * t * p[1].x, u * u * a.y + 2 * u * t * p[0].y + t * t * p[1].y));
				}
				break;
			case kCGPathElementAddCurveToPoint:
				for (int i = 1; i <= 256; i++) {
					double t = i / 256.0, u = 1 - t;
					add(CGPointMake(u * u * u * a.x + 3 * u * u * t * p[0].x + 3 * u * t * t * p[1].x + t * t * t * p[2].x, u * u * u * a.y + 3 * u * u * t * p[0].y + 3 * u * t * t * p[1].y + t * t * t * p[2].y));
				}
				break;
			}
		});
	const CGPoint *p = line.bytes;
	_length = 0;
	for (NSUInteger i = 1; i < line.length / sizeof(CGPoint); i++) _length += hypot(p[i].x - p[i - 1].x, p[i].y - p[i - 1].y);
	_line = line;
}
- (SKAction *)reversedAction
{
	[self _flatten];
	NSUInteger count = _line.length / sizeof(CGPoint);
	NSMutableData *back = [NSMutableData dataWithLength:_line.length];
	for (NSUInteger i = 0; i < count; i++) ((CGPoint *)back.mutableBytes)[i] = ((const CGPoint *)_line.bytes)[count - 1 - i];
	SKFollowPath *a = [self copy];
	CGPathRelease(a->_path);
	a->_path = CGPathCreateCopy([SKShapeNode shapeNodeWithPoints:back.mutableBytes count:count].path);
	return a;
}
- (void)_begin:(SKNode *)n
{
	[self _flatten];
	_origin = _isOffset ? n.position : CGPointZero;
}
- (void)_apply:(float)t node:(SKNode *)n
{
	const CGPoint *p = _line.bytes;
	NSUInteger count = _line.length / sizeof(CGPoint);
	if (count == 0) return;
	double left = _length * t;
	CGPoint at = p[0], direction = { 0, 0 };
	for (NSUInteger i = 1; i < count; i++) {
		double dx = p[i].x - p[i - 1].x, dy = p[i].y - p[i - 1].y, l = hypot(dx, dy);
		direction = CGPointMake(dx, dy);
		if ((float)left <= (float)l || i + 1 == count) {
			double f = MIN(left / l, 1);
			at = CGPointMake(p[i - 1].x + dx * f, p[i - 1].y + dy * f);
			break;
		}
		left -= l;
	}
	n.position = CGPointMake(at.x + _origin.x, at.y + _origin.y);
	if (_orient && t > 0 && count > 1) n.zRotation = atan2(direction.y, direction.x) - M_PI_2;
}
@end

@implementation SKPerformSelector
- (id)copyWithZone:(NSZone *)z
{
	SKPerformSelector *a = [super copyWithZone:z];
	a->_selector = _selector, a->_target = _target;
	return a;
}
- (void)_apply:(float)t node:(SKNode *)n
{
	NSMethodSignature *s = [_target methodSignatureForSelector:_selector];
	if (s == nil) return;
	NSInvocation *i = [NSInvocation invocationWithMethodSignature:s];
	i.selector = _selector;
	[i invokeWithTarget:_target];
}
@end

@implementation SKRunBlock
- (id)copyWithZone:(NSZone *)z
{
	SKRunBlock *a = [super copyWithZone:z];
	a->_block = _block, a->_queue = _queue;
	return a;
}
- (void)encodeWithCoder:(NSCoder *)c
{
	NSLog(@"SKAction: the block of an action isn't archived");
	[super encodeWithCoder:c];
}
- (void)_apply:(float)t node:(SKNode *)n
{
	if (_block == nil) return;
	if (_queue) dispatch_async(_queue, _block);
	else _block();
}
@end

@implementation SKCustomAction
- (id)copyWithZone:(NSZone *)z
{
	SKCustomAction *a = [super copyWithZone:z];
	a->_block = _block;
	return a;
}
- (void)encodeWithCoder:(NSCoder *)c
{
	NSLog(@"SKAction: the block of a custom action isn't archived");
	[super encodeWithCoder:c];
}
- (SKAction *)reversedAction { return [self _plainCopy]; }
- (void)_apply:(float)t node:(SKNode *)n { if (_block) _block(n, t * _duration); }
@end

@implementation SKRunAction
- (id)copyWithZone:(NSZone *)z
{
	SKRunAction *a = [super copyWithZone:z];
	a->_action = _action, a->_child = _child;
	return a;
}
- (void)encodeWithCoder:(NSCoder *)c
{
	[super encodeWithCoder:c];
	[c encodeObject:_action forKey:@"_action"];
	[c encodeObject:_child forKey:@"_subSpriteKey"];
	[c encodeObject:@YES forKey:@"_runOnSubSprite"];
	[c encodeObject:@NO forKey:@"_waitForKeyedAction"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
	if ((self = [super initWithCoder:c])) {
		_action = [c decodeObjectOfClass:SKAction.class forKey:@"_action"];
		_child = [[c decodeObjectOfClass:NSString.class forKey:@"_subSpriteKey"] copy];
	}
	return self;
}
- (SKAction *)reversedAction
{
	SKRunAction *a = [self _plainCopy];
	a->_action = [_action reversedAction];
	return a;
}
- (void)_apply:(float)t node:(SKNode *)n { if (_child && _action) [[n childNodeWithName:_child] runAction:_action]; }
- (BOOL)_endsSilently { return YES; }
@end

/* --- actions of actions --- */

static NSArray *reversed(NSArray<SKAction *> *actions, BOOL order)
{
	NSMutableArray *all = [NSMutableArray array];
	for (SKAction *a in order ? actions.reverseObjectEnumerator.allObjects : actions) [all addObject:[a reversedAction]];
	return all;
}

static NSArray *decoded(NSCoder *c)
{
	NSArray *a = [c decodeObjectOfClasses:[NSSet setWithObjects:NSArray.class, SKAction.class, nil] forKey:@"_actions"];
	return [a isKindOfClass:NSArray.class] ? a : @[];
}

@implementation SKSequence
- (id)copyWithZone:(NSZone *)z
{
	SKSequence *a = [super copyWithZone:z];
	a->_actions = copies(_actions);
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
	if ((self = [super initWithCoder:c])) _actions = decoded(c);
	return self;
}
- (NSArray<SKAction *> *)_inner { return _actions; }
- (SKAction *)reversedAction { return [SKAction sequence:reversed(_actions, YES)]; }
- (void)_restart
{
	[super _restart];
	_index = 0, _since = 0;
	for (SKAction *a in _actions) [a _restart];
}
- (double)_step:(double)time node:(SKNode *)n
{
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

@implementation SKGroup
- (id)copyWithZone:(NSZone *)z
{
	SKGroup *a = [super copyWithZone:z];
	a->_actions = copies(_actions);
	return a;
}
- (void)encodeWithCoder:(NSCoder *)c
{
	[super encodeWithCoder:c];
	[c encodeObject:_actions forKey:@"_actions"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
	if ((self = [super initWithCoder:c])) _actions = decoded(c);
	return self;
}
- (NSArray<SKAction *> *)_inner { return _actions; }
- (SKAction *)reversedAction { return [SKAction group:reversed(_actions, NO)]; }
- (void)_restart
{
	[super _restart];
	_ended = [NSMutableIndexSet indexSet];
	_last = 0;
	for (SKAction *a in _actions) [a _restart];
}
- (double)_step:(double)time node:(SKNode *)n
{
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

@implementation SKRepeat
- (id)copyWithZone:(NSZone *)z
{
	SKRepeat *a = [super copyWithZone:z];
	a->_action = [_action copy], a->_count = _count, a->_forever = _forever;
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
	if ((self = [super initWithCoder:c])) {
		_action = [c decodeObjectOfClass:SKAction.class forKey:@"_repeatedAction"];
		_forever = num(c, @"_forever") != 0;
		_count = [[c decodeObjectOfClass:NSNumber.class forKey:@"_timesToRepeat"] unsignedIntegerValue];
	}
	return self;
}
- (NSArray<SKAction *> *)_inner { return _action ? @[ _action ] : nil; }
- (SKAction *)reversedAction
{
	SKAction *back = [_action reversedAction];
	return _forever ? [SKAction repeatActionForever:back] : [SKAction repeatAction:back count:_count];
}
- (void)_restart
{
	[super _restart];
	_done = 0, _since = 0;
	[_action _restart];
}
- (double)_step:(double)time node:(SKNode *)n
{
	double inner = [self _innerTime:time];
	while (_action && (_forever || _done < _count)) {
		double end = [_action _step:MAX(0, inner - _since) node:n];
		if (!isfinite(end)) return INFINITY;
		_since += end;
		_done++;
		[_action _restart];
		if (_forever && end <= 0) { /* what takes no time is done once a frame */
			_since = inner;
			return INFINITY;
		}
	}
	return _speed > 0 ? MIN(time, _since / _speed) : 0;
}
@end
