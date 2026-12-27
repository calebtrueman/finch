/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Constraints and transitions. */
#import "SK_Finch.h"

@implementation SKRange
@synthesize lowerLimit = _lowerLimit, upperLimit = _upperLimit;
+ (BOOL)supportsSecureCoding { return YES; }
- (instancetype)initWithLowerLimit:(CGFloat)lower upperLimit:(CGFloat)upper
{
	if ((self = [super init])) _lowerLimit = lower, _upperLimit = upper;
	return self;
}
- (instancetype)init { return [self initWithLowerLimit:-DBL_MAX upperLimit:DBL_MAX]; }
+ (instancetype)rangeWithLowerLimit:(CGFloat)l upperLimit:(CGFloat)u { return [[self alloc] initWithLowerLimit:l upperLimit:u]; }
+ (instancetype)rangeWithLowerLimit:(CGFloat)l { return [self rangeWithLowerLimit:l upperLimit:DBL_MAX]; }
+ (instancetype)rangeWithUpperLimit:(CGFloat)u { return [self rangeWithLowerLimit:-DBL_MAX upperLimit:u]; }
+ (instancetype)rangeWithConstantValue:(CGFloat)v { return [self rangeWithLowerLimit:v upperLimit:v]; }
+ (instancetype)rangeWithValue:(CGFloat)v variance:(CGFloat)d { return [self rangeWithLowerLimit:v - d upperLimit:v + d]; }
+ (instancetype)rangeWithNoLimits { return [[self alloc] init]; }
- (id)copyWithZone:(NSZone *)z { return [[self.class allocWithZone:z] initWithLowerLimit:_lowerLimit upperLimit:_upperLimit]; }
- (void)encodeWithCoder:(NSCoder *)c
{
	[c encodeDouble:_lowerLimit forKey:@"_lowerLimit"];
	[c encodeDouble:_upperLimit forKey:@"_upperLimit"];
}
- (instancetype)initWithCoder:(NSCoder *)c { return [self initWithLowerLimit:[c decodeDoubleForKey:@"_lowerLimit"] upperLimit:[c decodeDoubleForKey:@"_upperLimit"]]; }
- (NSString *)description { return [NSString stringWithFormat:@"<%@> lowerLimit:%.2f upperLimit:%.2f", self.class, _lowerLimit, _upperLimit]; }
@end

static double within(SKRange *r, double v) { return r == nil ? v : v < r.lowerLimit ? r.lowerLimit : v > r.upperLimit ? r.upperLimit : v; }

@interface SKPositionConstraint : SKConstraint { @public SKRange *_xRange, *_yRange; } @end
@interface SKRotationConstraint : SKConstraint { @public SKRange *_zRotationRange; } @end
@interface SKDistanceConstraint : SKConstraint { @public SKRange *_distanceRange; SKNode *_node; CGPoint _point; } @end
@interface SKOrientationConstraint : SKConstraint { @public SKRange *_offset; SKNode *_node; CGPoint _point; } @end

@implementation SKConstraint
@synthesize enabled = _enabled, referenceNode = _referenceNode;
+ (BOOL)supportsSecureCoding { return YES; }
- (instancetype)init
{
	if ((self = [super init])) _enabled = YES;
	return self;
}
- (id)copyWithZone:(NSZone *)z
{
	SKConstraint *c = [[self.class allocWithZone:z] init];
	c->_enabled = _enabled, c->_referenceNode = _referenceNode;
	return c;
}
- (void)encodeWithCoder:(NSCoder *)c
{
	[c encodeBool:_enabled forKey:@"_enabled"];
	[c encodeObject:_referenceNode forKey:@"_referenceNode"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
	if ((self = [super init])) {
		_enabled = [c decodeBoolForKey:@"_enabled"];
		_referenceNode = [c decodeObjectOfClass:SKNode.class forKey:@"_referenceNode"];
	}
	return self;
}
- (void)_applyTo:(SKNode *)node { }
- (NSString *)description { return [NSString stringWithFormat:@"<SKConstraint> enabled: %@", _enabled ? @"YES" : @"NO"]; }

+ (instancetype)_x:(SKRange *)x y:(SKRange *)y
{
	SKPositionConstraint *c = [[SKPositionConstraint alloc] init];
	c->_xRange = x, c->_yRange = y;
	return c;
}
+ (instancetype)positionX:(SKRange *)r { return [self _x:r y:nil]; }
+ (instancetype)positionY:(SKRange *)r { return [self _x:nil y:r]; }
+ (instancetype)positionX:(SKRange *)x Y:(SKRange *)y { return [self _x:x y:y]; }

+ (instancetype)_distance:(SKRange *)r point:(CGPoint)p node:(SKNode *)n
{
	SKDistanceConstraint *c = [[SKDistanceConstraint alloc] init];
	c->_distanceRange = r, c->_point = p, c->_node = n;
	return c;
}
+ (instancetype)distance:(SKRange *)r toNode:(SKNode *)n { return [self _distance:r point:CGPointZero node:n]; }
+ (instancetype)distance:(SKRange *)r toPoint:(CGPoint)p { return [self _distance:r point:p node:nil]; }
+ (instancetype)distance:(SKRange *)r toPoint:(CGPoint)p inNode:(SKNode *)n { return [self _distance:r point:p node:n]; }

+ (instancetype)zRotation:(SKRange *)r
{
	SKRotationConstraint *c = [[SKRotationConstraint alloc] init];
	c->_zRotationRange = r;
	return c;
}
+ (instancetype)_orient:(CGPoint)p node:(SKNode *)n offset:(SKRange *)r
{
	SKOrientationConstraint *c = [[SKOrientationConstraint alloc] init];
	c->_offset = r, c->_point = p, c->_node = n;
	return c;
}
+ (instancetype)orientToNode:(SKNode *)n offset:(SKRange *)r { return [self _orient:CGPointZero node:n offset:r]; }
+ (instancetype)orientToPoint:(CGPoint)p offset:(SKRange *)r { return [self _orient:p node:nil offset:r]; }
+ (instancetype)orientToPoint:(CGPoint)p inNode:(SKNode *)n offset:(SKRange *)r { return [self _orient:p node:n offset:r]; }
@end

/* The point that a constraint is about, in the coordinates of the node's parent (which it is in already without a node of its own). */
static CGPoint aim(SKNode *node, CGPoint point, SKNode *in)
{
	if (in == nil) return point;
	point = CGPointApplyAffineTransform(point, [in _worldTransform]);
	return node.parent ? CGPointApplyAffineTransform(point, CGAffineTransformInvert([node.parent _worldTransform])) : point;
}

@implementation SKPositionConstraint
- (id)copyWithZone:(NSZone *)z { SKPositionConstraint *c = [super copyWithZone:z]; c->_xRange = _xRange, c->_yRange = _yRange; return c; }
- (void)encodeWithCoder:(NSCoder *)c { [super encodeWithCoder:c]; [c encodeObject:_xRange forKey:@"_xRange"]; [c encodeObject:_yRange forKey:@"_yRange"]; }
- (instancetype)initWithCoder:(NSCoder *)c
{
	if ((self = [super initWithCoder:c])) _xRange = [c decodeObjectOfClass:SKRange.class forKey:@"_xRange"], _yRange = [c decodeObjectOfClass:SKRange.class forKey:@"_yRange"];
	return self;
}
- (void)_applyTo:(SKNode *)n
{
	if (!self.enabled) return;
	CGPoint p = n.position;
	SKNode *in = self.referenceNode, *parent = n.parent;
	if (in && parent) p = [in convertPoint:p fromNode:parent];
	p = CGPointMake(within(_xRange, p.x), within(_yRange, p.y));
	n.position = in && parent ? [parent convertPoint:p fromNode:in] : p;
}
@end

@implementation SKRotationConstraint
- (id)copyWithZone:(NSZone *)z { SKRotationConstraint *c = [super copyWithZone:z]; c->_zRotationRange = _zRotationRange; return c; }
- (void)encodeWithCoder:(NSCoder *)c { [super encodeWithCoder:c]; [c encodeObject:_zRotationRange forKey:@"_zRotationRange"]; }
- (instancetype)initWithCoder:(NSCoder *)c
{
	if ((self = [super initWithCoder:c])) _zRotationRange = [c decodeObjectOfClass:SKRange.class forKey:@"_zRotationRange"];
	return self;
}
- (void)_applyTo:(SKNode *)n { if (self.enabled) n.zRotation = within(_zRotationRange, n.zRotation); }
@end

@implementation SKDistanceConstraint
- (id)copyWithZone:(NSZone *)z { SKDistanceConstraint *c = [super copyWithZone:z]; c->_distanceRange = _distanceRange, c->_node = _node, c->_point = _point; return c; }
- (void)encodeWithCoder:(NSCoder *)c { [super encodeWithCoder:c]; [c encodeObject:_distanceRange forKey:@"_distanceRange"]; [c encodeObject:_node forKey:@"_node"]; [c encodePoint:_point forKey:@"_point"]; }
- (instancetype)initWithCoder:(NSCoder *)c
{
	if ((self = [super initWithCoder:c])) _distanceRange = [c decodeObjectOfClass:SKRange.class forKey:@"_distanceRange"], _node = [c decodeObjectOfClass:SKNode.class forKey:@"_node"], _point = [c decodePointForKey:@"_point"];
	return self;
}
- (void)_applyTo:(SKNode *)n
{
	if (!self.enabled) return;
	CGPoint to = aim(n, _point, _node), p = n.position;
	double d = hypot(p.x - to.x, p.y - to.y), wanted = within(_distanceRange, d);
	if (d == wanted) return;
	if (d == 0) p.x += wanted;
	else p = CGPointMake(to.x + (p.x - to.x) * wanted / d, to.y + (p.y - to.y) * wanted / d);
	n.position = p;
}
@end

@implementation SKOrientationConstraint
- (id)copyWithZone:(NSZone *)z { SKOrientationConstraint *c = [super copyWithZone:z]; c->_offset = _offset, c->_node = _node, c->_point = _point; return c; }
- (void)encodeWithCoder:(NSCoder *)c { [super encodeWithCoder:c]; [c encodeObject:_offset forKey:@"_offset"]; [c encodeObject:_node forKey:@"_node"]; [c encodePoint:_point forKey:@"_point"]; }
- (instancetype)initWithCoder:(NSCoder *)c
{
	if ((self = [super initWithCoder:c])) _offset = [c decodeObjectOfClass:SKRange.class forKey:@"_offset"], _node = [c decodeObjectOfClass:SKNode.class forKey:@"_node"], _point = [c decodePointForKey:@"_point"];
	return self;
}
- (void)_applyTo:(SKNode *)n
{
	if (!self.enabled) return;
	CGPoint to = aim(n, _point, _node), p = n.position;
	/* (macOS's angles are from -π/2 up to 3π/2, and a rotation is held between them as it is, whole turns and all) */
	double angle = atan2(to.y - p.y, to.x - p.x);
	if (angle < -M_PI_2) angle += 2 * M_PI;
	n.zRotation = angle + within(_offset, n.zRotation - angle);
}
@end

@implementation SKReachConstraints
@synthesize lowerAngleLimit = _lowerAngleLimit, upperAngleLimit = _upperAngleLimit;
+ (BOOL)supportsSecureCoding { return YES; }
- (instancetype)initWithLowerAngleLimit:(CGFloat)l upperAngleLimit:(CGFloat)u
{
	if ((self = [super init])) _lowerAngleLimit = l, _upperAngleLimit = u;
	return self;
}
- (instancetype)init { return [self initWithLowerAngleLimit:0 upperAngleLimit:2 * M_PI]; }
- (id)copyWithZone:(NSZone *)z { return [[self.class allocWithZone:z] initWithLowerAngleLimit:_lowerAngleLimit upperAngleLimit:_upperAngleLimit]; }
- (void)encodeWithCoder:(NSCoder *)c
{
	[c encodeDouble:_lowerAngleLimit forKey:@"_lowerAngleLimit"];
	[c encodeDouble:_upperAngleLimit forKey:@"_upperAngleLimit"];
}
- (instancetype)initWithCoder:(NSCoder *)c { return [self initWithLowerAngleLimit:[c decodeDoubleForKey:@"_lowerAngleLimit"] upperAngleLimit:[c decodeDoubleForKey:@"_upperAngleLimit"]]; }
@end

/* --- transitions: two pictures and how far it is --- */

enum { kCross, kFade, kFlipH, kFlipV, kReveal, kMoveIn, kPush, kOpenH, kOpenV, kCloseH, kCloseV, kDoorway, kFilter };

@implementation SKTransition
@synthesize pausesIncomingScene = _pausesIncomingScene, pausesOutgoingScene = _pausesOutgoingScene;

- (instancetype)init
{
	if ((self = [super init])) _pausesIncomingScene = _pausesOutgoingScene = YES;
	return self;
}
- (id)copyWithZone:(NSZone *)z
{
	SKTransition *t = [[self.class allocWithZone:z] init];
	t->_kind = _kind, t->_direction = _direction, t->_duration = _duration, t->_color = _color, t->_filter = _filter;
	t->_pausesIncomingScene = _pausesIncomingScene, t->_pausesOutgoingScene = _pausesOutgoingScene;
	return t;
}
+ (SKTransition *)_kind:(int)kind duration:(double)sec
{
	SKTransition *t = [[SKTransition alloc] init];
	t->_kind = kind, t->_duration = sec, t->_color = (SKRGBA){ 0, 0, 0, 1 };
	return t;
}
+ (SKTransition *)_kind:(int)kind direction:(SKTransitionDirection)d duration:(double)sec
{
	SKTransition *t = [self _kind:kind duration:sec];
	t->_direction = d;
	return t;
}
+ (SKTransition *)crossFadeWithDuration:(NSTimeInterval)s { return [self _kind:kCross duration:s]; }
+ (SKTransition *)fadeWithDuration:(NSTimeInterval)s { return [self _kind:kFade duration:s]; }
+ (SKTransition *)fadeWithColor:(NSColor *)color duration:(NSTimeInterval)s
{
	SKTransition *t = [self _kind:kFade duration:s];
	t->_color = SKRGBAFromColor(color);
	return t;
}
+ (SKTransition *)flipHorizontalWithDuration:(NSTimeInterval)s { return [self _kind:kFlipH duration:s]; }
+ (SKTransition *)flipVerticalWithDuration:(NSTimeInterval)s { return [self _kind:kFlipV duration:s]; }
+ (SKTransition *)revealWithDirection:(SKTransitionDirection)d duration:(NSTimeInterval)s { return [self _kind:kReveal direction:d duration:s]; }
+ (SKTransition *)moveInWithDirection:(SKTransitionDirection)d duration:(NSTimeInterval)s { return [self _kind:kMoveIn direction:d duration:s]; }
+ (SKTransition *)pushWithDirection:(SKTransitionDirection)d duration:(NSTimeInterval)s { return [self _kind:kPush direction:d duration:s]; }
+ (SKTransition *)doorsOpenHorizontalWithDuration:(NSTimeInterval)s { return [self _kind:kOpenH duration:s]; }
+ (SKTransition *)doorsOpenVerticalWithDuration:(NSTimeInterval)s { return [self _kind:kOpenV duration:s]; }
+ (SKTransition *)doorsCloseHorizontalWithDuration:(NSTimeInterval)s { return [self _kind:kCloseH duration:s]; }
+ (SKTransition *)doorsCloseVerticalWithDuration:(NSTimeInterval)s { return [self _kind:kCloseV duration:s]; }
+ (SKTransition *)doorwayWithDuration:(NSTimeInterval)s { return [self _kind:kDoorway duration:s]; }
+ (SKTransition *)transitionWithCIFilter:(CIFilter *)filter duration:(NSTimeInterval)s
{
	SKTransition *t = [self _kind:kFilter duration:s];
	t->_filter = [filter copy];
	return t;
}

- (void)_drawFrom:(SKTexture *)from to:(SKTexture *)to ratio:(double)t in:(_SKPixels *)target
{
	double w = target->width, h = target->height;
	CGRect all = CGRectMake(0, 0, w, h);
	CGImageRef a = [[from _pixels] copyImage], b = [[to _pixels] copyImage];
	CGContextRef c = [target createContext];
	/* the way things go, y upwards */
	double dx = _direction == SKTransitionDirectionRight ? w : _direction == SKTransitionDirectionLeft ? -w : 0;
	double dy = _direction == SKTransitionDirectionUp ? h : _direction == SKTransitionDirectionDown ? -h : 0;
	/* half of a picture, moved */
	void (^half)(CGImageRef, CGRect, double, double) = ^(CGImageRef image, CGRect part, double mx, double my) {
		CGContextSaveGState(c);
		CGContextTranslateCTM(c, mx, my);
		CGContextClipToRect(c, part);
		CGContextDrawImage(c, all, image);
		CGContextRestoreGState(c);
	};
	CGRect left = CGRectMake(0, 0, w / 2, h), right = CGRectMake(w / 2, 0, w / 2, h), low = CGRectMake(0, 0, w, h / 2), high = CGRectMake(0, h / 2, w, h / 2);
	CGContextSetRGBFillColor(c, 0, 0, 0, 1);
	CGContextFillRect(c, all);
	switch (_kind) {
	case kFade: {
		CGContextDrawImage(c, all, t < 0.5 ? a : b);
		CGContextSetRGBFillColor(c, _color.r, _color.g, _color.b, _color.a * (1 - fabs(2 * t - 1)));
		CGContextFillRect(c, all);
		break;
	}
	case kFlipH:
	case kFlipV: {
		double s = MAX(fabs(cos(t * M_PI)), 1e-3);
		CGContextTranslateCTM(c, w / 2, h / 2);
		CGContextScaleCTM(c, _kind == kFlipH ? 1 : s, _kind == kFlipH ? s : 1);
		CGContextTranslateCTM(c, -w / 2, -h / 2);
		CGContextDrawImage(c, all, t < 0.5 ? a : b);
		break;
	}
	case kReveal:
		CGContextDrawImage(c, all, b);
		CGContextDrawImage(c, CGRectOffset(all, dx * t, dy * t), a);
		break;
	case kMoveIn:
		CGContextDrawImage(c, all, a);
		CGContextDrawImage(c, CGRectOffset(all, dx * (t - 1), dy * (t - 1)), b);
		break;
	case kPush:
		CGContextDrawImage(c, CGRectOffset(all, dx * t, dy * t), a);
		CGContextDrawImage(c, CGRectOffset(all, dx * (t - 1), dy * (t - 1)), b);
		break;
	case kOpenH:
	case kDoorway:
		if (_kind == kDoorway) {
			double s = 0.5 + 0.5 * t; /* it comes nearer */
			CGContextDrawImage(c, CGRectMake(w * (1 - s) / 2, h * (1 - s) / 2, w * s, h * s), b);
		} else {
			CGContextDrawImage(c, all, b);
		}
		half(a, left, -w / 2 * t, 0);
		half(a, right, w / 2 * t, 0);
		break;
	case kOpenV:
		CGContextDrawImage(c, all, b);
		half(a, low, 0, -h / 2 * t);
		half(a, high, 0, h / 2 * t);
		break;
	case kCloseH:
		CGContextDrawImage(c, all, a);
		half(b, left, -w / 2 * (1 - t), 0);
		half(b, right, w / 2 * (1 - t), 0);
		break;
	case kCloseV:
		CGContextDrawImage(c, all, a);
		half(b, low, 0, -h / 2 * (1 - t));
		half(b, high, 0, h / 2 * (1 - t));
		break;
	case kFilter: {
		CIFilter *f = [_filter copy];
		[f setValue:[CIImage imageWithCGImage:a] forKey:kCIInputImageKey];
		[f setValue:[CIImage imageWithCGImage:b] forKey:kCIInputTargetImageKey];
		[f setValue:@(t) forKey:kCIInputTimeKey];
		CIImage *out = f.outputImage;
		CGImageRef made = out ? [[CIContext context] createCGImage:out fromRect:all] : NULL;
		CGContextDrawImage(c, all, made ?: b);
		CGImageRelease(made);
		break;
	}
	default:
		CGContextDrawImage(c, all, a);
		CGContextSetAlpha(c, t);
		CGContextDrawImage(c, all, b);
	}
	CGContextRelease(c);
	CGImageRelease(a);
	CGImageRelease(b);
}
@end
