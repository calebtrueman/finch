/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Bodies, joints, contacts and the world they move in, on Box2D 2.3 (physics.sh). Outside there are
 * points, 150 of them in a metre; inside metres, kilograms and seconds. The world goes forward in
 * steps of 1/120 s, whatever the frames are. See docs/design/SPRITEKIT.md.
 */
#include "Box2D/Box2D.h"
#import "SK_Finch.h"
#include "SKOutline.h"
#include <algorithm>
#include <memory>
#include <unordered_map>

static const float metre = SK_POINTS_PER_METRE, perMetre = 1 / SK_POINTS_PER_METRE;
static b2Vec2 vec(CGPoint p) { return b2Vec2((float)(p.x * perMetre), (float)(p.y * perMetre)); }
static b2Vec2 vec(CGVector v) { return b2Vec2((float)(v.dx * perMetre), (float)(v.dy * perMetre)); }
static CGPoint point(b2Vec2 v) { return CGPointMake(v.x * metre, v.y * metre); }
static CGVector vector(b2Vec2 v) { return CGVectorMake(v.x * metre, v.y * metre); }

/* The skin around a shape, in metres. */
static const float skin = 0.009f, rectangleSkin = 0.001f;

namespace {

/* What a body is made of. (The numbers are in archives.) */
enum Type { Unknown, Circle, Rectangle, ConvexPolygon, Edge, EdgeChain, EdgeLoop, Compound };
NSString *const typeNames[] = { @"Unknown", @"Circle", @"Rectangle", @"Polygon", @"Edge", @"EdgeChain", @"EdgeLoop", @"Compound" };

struct Shape {
	Type type;
	std::vector<SKPoint2> points; /* metres; of a circle, the middle */
	float radius = 0;
	float density = 1, friction = 0.2f, restitution = 0.2f;

	/* For Box2D, as large as the node is. */
	std::unique_ptr<b2Shape> made(float sx, float sy) const
	{
		std::vector<b2Vec2> p;
		for (SKPoint2 v : points) p.push_back(b2Vec2(v.x * sx, v.y * sy));
		switch (type) {
		case Circle: {
			auto s = std::make_unique<b2CircleShape>();
			s->m_p = p[0], s->m_radius = radius * fabsf(sx);
			return s;
		}
		case Rectangle:
		case ConvexPolygon: {
			/* (not with Set, which takes corners less than 7 points apart for one) */
			auto s = std::make_unique<b2PolygonShape>();
			if (sx * sy < 0) std::reverse(p.begin(), p.end());
			s->m_count = (int32)p.size();
			s->m_radius = type == Rectangle ? rectangleSkin : skin;
			b2Vec2 middle(0, 0);
			float all = 0;
			for (size_t i = 0; i < p.size(); i++) {
				b2Vec2 a = p[i], b = p[(i + 1) % p.size()], edge = b - a;
				s->m_vertices[i] = a;
				s->m_normals[i].Set(edge.y, -edge.x);
				s->m_normals[i].Normalize();
				float part = b2Cross(a - p[0], b - p[0]) / 2;
				all += part;
				middle += part / 3 * ((a - p[0]) + (b - p[0]));
			}
			if (all > 0) middle *= 1 / all;
			s->m_centroid = middle + p[0];
			return s;
		}
		case Edge: {
			auto s = std::make_unique<b2EdgeShape>();
			s->Set(p[0], p[1]);
			s->m_radius = skin;
			return s;
		}
		default: {
			auto s = std::make_unique<b2ChainShape>();
			if (type == EdgeLoop) s->CreateLoop(p.data(), (int32)p.size());
			else s->CreateChain(p.data(), (int32)p.size());
			s->m_radius = skin;
			return s;
		}
		}
	}
	float area(float sx, float sy) const
	{
		if (type != Circle && type != Rectangle && type != ConvexPolygon) return 0;
		b2MassData m;
		made(sx, sy)->ComputeMass(&m, 1);
		return m.mass;
	}
};

struct Listener;

} // namespace

/* What macOS's are instances of, and call themselves in archives. */
@interface PKPhysicsBody : SKPhysicsBody
@end
@interface PKPhysicsWorld : SKPhysicsWorld
@end
@interface PKPhysicsContact : SKPhysicsContact
@end

@interface SKPhysicsBody () {
@package
	Type _type;
	b2BodyType _moving; /* what it is when it's dynamic: edges don't fall */
	BOOL _dynamic, _pinned, _allowsRotation, _precise, _affectedByGravity, _resting;
	float _charge, _linearDamping, _angularDamping;
	uint32_t _category, _collision, _contactTest, _field;
	b2Vec2 _velocity;
	float _angularVelocity;
	std::vector<Shape> _shapes;
	std::vector<std::vector<b2Fixture *>> _none;
	CGPoint _p0, _p1; /* as it was asked for, for archives */
	CGSize _size;
	double _radius;
	CGPathRef _path;

	SKPhysicsWorld *__unsafe_unretained _world;
	b2Body *_body;
	NSMutableArray<SKPhysicsJoint *> *_joints;
	SKPhysicsJoint *_pin; /* the one that holds a pinned body */
	SKVec2 _shapeScale;
	CGPoint _place; /* the node's when it was last the same as the body's */
	double _angle;
}
- (void)_refilter;
@end

@interface SKPhysicsContact () {
@package
	SKPhysicsBody *_a, *_b;
	CGPoint _point;
	CGVector _normal;
	CGFloat _impulse;
	BOOL _began, _ended;
}
@end

@interface SKPhysicsJoint () {
@package
	SKPhysicsBody *_a, *_b;
	b2Joint *_joint;
	SKPhysicsWorld *__unsafe_unretained _world;
	BOOL _implicit;
}
- (b2Joint *)_makeIn:(b2World *)world;
@end

@interface SKPhysicsWorld () {
@package
	NSMutableArray<SKPhysicsBody *> *_bodies;
	NSMutableArray<SKPhysicsJoint *> *_joints;
	NSMutableArray<SKFieldNode *> *_fields;
	SKPhysicsBody *_ground; /* what a body of the scene is pinned to */
	std::unique_ptr<b2World> _b2;
	std::unique_ptr<Listener> _listener;
	NSMutableArray<void (^)(void)> *_late; /* what a field's block asked for in the middle of a step */
	double _behind; /* the time that hasn't been stepped through yet */
	double _time;
	float _speed;
	CGVector _gravity;
	id<SKPhysicsContactDelegate> __unsafe_unretained _contactDelegate;
}
@end

namespace {

SKPhysicsBody *owner(b2Fixture *f) { return (__bridge SKPhysicsBody *)f->GetBody()->GetUserData(); }

struct Listener : b2ContactListener, b2ContactFilter, b2BodyForces {
	SKPhysicsWorld *__unsafe_unretained world;
	/* The contacts that something happened to in this frame, in that order. */
	std::unordered_map<b2Contact *, SKPhysicsContact *> records;
	NSMutableArray<SKPhysicsContact *> *order = [NSMutableArray array];

	/* A contact is there if either side collides with the other or wants to know of it. */
	bool ShouldCollide(b2Fixture *a, b2Fixture *b) override
	{
		SKPhysicsBody *x = owner(a), *y = owner(b);
		return ((x->_collision | x->_contactTest) & y->_category) || ((y->_collision | y->_contactTest) & x->_category);
	}
	static bool tells(b2Contact *c)
	{
		SKPhysicsBody *a = owner(c->GetFixtureA()), *b = owner(c->GetFixtureB());
		return (a->_contactTest & b->_category) || (b->_contactTest & a->_category);
	}
	SKPhysicsContact *record(b2Contact *c, const b2ContactImpulse *impulse)
	{
		if (world->_contactDelegate == nil) return nil;
		SKPhysicsContact *__strong &r = records[c];
		if (r == nil) {
			r = [[SKPhysicsContact alloc] init];
			r->_a = owner(c->GetFixtureA()), r->_b = owner(c->GetFixtureB());
			[order addObject:r];
		}
		int32 count = c->GetManifold()->pointCount;
		if (count > 0) {
			b2WorldManifold m;
			c->GetWorldManifold(&m);
			float most = (float)(r->_impulse * perMetre);
			b2Vec2 at = m.points[0];
			for (int32 i = 0; impulse && i < count; i++)
				if (impulse->normalImpulses[i] > most) most = impulse->normalImpulses[i], at = m.points[i];
			r->_impulse = most * metre;
			r->_normal = CGVectorMake(m.normal.x, m.normal.y);
			r->_point = point(at);
		}
		return r;
	}
	void BeginContact(b2Contact *c) override
	{
		if (!tells(c)) return;
		if (SKPhysicsContact *r = record(c, NULL)) r->_began = YES;
	}
	void EndContact(b2Contact *c) override
	{
		/* (still touching: one of the bodies is taken away, which isn't told) */
		if (c->IsTouching() || !tells(c)) return;
		if (SKPhysicsContact *r = record(c, NULL)) r->_ended = YES;
	}
	/* Where neither gives way, there is only the touch to tell of. */
	void PreSolve(b2Contact *c, const b2Manifold *) override
	{
		SKPhysicsBody *a = owner(c->GetFixtureA()), *b = owner(c->GetFixtureB());
		if (!(a->_collision & b->_category) && !(b->_collision & a->_category)) c->SetEnabled(false);
	}
	void PostSolve(b2Contact *c, const b2ContactImpulse *impulse) override { record(c, impulse); }

	void tell()
	{
		NSArray<SKPhysicsContact *> *all = [order copy];
		[order removeAllObjects];
		records.clear();
		for (SKPhysicsContact *c in all) {
			id<SKPhysicsContactDelegate> d = world->_contactDelegate;
			if (c->_began && [d respondsToSelector:@selector(didBeginContact:)]) [d didBeginContact:c];
			d = world->_contactDelegate;
			if (c->_ended && [d respondsToSelector:@selector(didEndContact:)]) [d didEndContact:c];
		}
	}

	void Integrate(b2Body *body, const b2Vec2 &own, float32 h, b2Vec2 &v) override
	{
		SKPhysicsBody *b = (__bridge SKPhysicsBody *)body->GetUserData();
		b2Vec2 at = body->GetWorldCenter();
		simd_float3 p = simd_make_float3(at.x, at.y, 0), speed = simd_make_float3(v.x, v.y, 0);
		if (SKFieldsVelocity(world->_fields, b->_field, p, &speed)) {
			v.Set(speed.x, speed.y);
			return;
		}
		float mass = body->GetMass(), on = b->_affectedByGravity;
		simd_float3 weight = simd_make_float3((float)world->_gravity.dx * on * mass, (float)world->_gravity.dy * on * mass, 0);
		simd_float3 f = SKFieldsForce(world->_fields, b->_field, p, speed, mass, b->_charge, world->_time, weight);
		/* (rounded after the product and after the sum, as on macOS: a long fall shows it) */
		float per = h * (mass > 0 ? 1 / mass : 0);
		float x = (f.x + own.x) * per, y = (f.y + own.y) * per;
		v.x += x, v.y += y;
	}
};

/* The points of a path: curves in pieces of about `spacing` points, or in `pieces`. */
std::vector<SKPoint2> flat(CGPathRef path, float spacing, int pieces)
{
	__block std::vector<SKPoint2> all;
	__block bool closed = false;
	if (path == NULL) return all;
	CGPathApplyWithBlock(path, ^(const CGPathElement *e) {
		if (closed || (all.empty() && e->type != kCGPathElementMoveToPoint)) return;
		auto p = [&](int i) { return SKPoint2{ (float)e->points[i].x, (float)e->points[i].y }; };
		if (e->type == kCGPathElementMoveToPoint || e->type == kCGPathElementAddLineToPoint) {
			all.push_back(p(0));
		} else if (e->type == kCGPathElementCloseSubpath) {
			all.push_back(all[0]);
			closed = true;
		} else {
			SKPoint2 a = all.back(), b = p(0), c = p(1), d = e->type == kCGPathElementAddCurveToPoint ? p(2) : c;
			auto on = [&](float t) {
				float u = 1 - t;
				if (e->type == kCGPathElementAddQuadCurveToPoint) return SKPoint2{ u * u * a.x + 2 * u * t * b.x + t * t * c.x, u * u * a.y + 2 * u * t * b.y + t * t * c.y };
				return SKPoint2{ u * u * u * a.x + 3 * u * u * t * b.x + 3 * u * t * t * c.x + t * t * t * d.x, u * u * u * a.y + 3 * u * u * t * b.y + 3 * u * t * t * c.y + t * t * t * d.y };
			};
			int count = pieces;
			if (spacing > 0) {
				float length = 0;
				SKPoint2 last = a;
				for (int i = 0; i <= pieces; i++) {
					SKPoint2 q = on((float)i / pieces);
					length += hypotf(q.x - last.x, q.y - last.y);
					last = q;
				}
				count = MAX(1, (int)MIN(length / spacing, 10000));
			}
			for (int i = 0; i <= count; i++) all.push_back(on((float)((double)i / count)));
		}
	});
	return all;
}

/* In metres, without a point twice in a row, or the first one again at the end. */
std::vector<SKPoint2> clean(const std::vector<SKPoint2> &from)
{
	std::vector<SKPoint2> p;
	auto same = [](SKPoint2 a, SKPoint2 b) { return (a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y) <= 0x1p-46f; };
	for (SKPoint2 v : from) {
		SKPoint2 q = { v.x * perMetre, v.y * perMetre };
		if (!isfinite(q.x) || !isfinite(q.y)) continue;
		if (p.empty() || !same(p.back(), q)) p.push_back(q);
	}
	while (p.size() > 1 && same(p.back(), p[0])) p.pop_back();
	return p;
}

/* The circle that a path is, as Core Graphics makes one. */
bool isCircle(CGPathRef path, CGPoint *middle, double *radius)
{
	__block int curves = 0, others = 0;
	CGPathApplyWithBlock(path, ^(const CGPathElement *e) {
		if (e->type == kCGPathElementAddCurveToPoint) curves++;
		else if (e->type == kCGPathElementAddLineToPoint || e->type == kCGPathElementAddQuadCurveToPoint) others++;
	});
	CGRect r = CGPathGetPathBoundingBox(path);
	if (curves != 4 || others || CGRectIsEmpty(r) || fabs(r.size.width - r.size.height) > 1e-6 * r.size.width) return false;
	*middle = CGPointMake(CGRectGetMidX(r), CGRectGetMidY(r)), *radius = r.size.width / 2;
	for (SKPoint2 p : flat(path, 0, 8))
		if (fabs(hypot(p.x - middle->x, p.y - middle->y) - *radius) > 1e-3 * *radius) return false;
	return true;
}

} // namespace

/* --- bodies --- */

@implementation SKPhysicsBody
@synthesize node = _node;

+ (instancetype)allocWithZone:(NSZone *)zone { return self == PKPhysicsBody.class ? [super allocWithZone:zone] : (id)[PKPhysicsBody allocWithZone:zone]; }
+ (BOOL)supportsSecureCoding { return YES; }

- (instancetype)init
{
	if ((self = [super init])) {
		_moving = b2_dynamicBody;
		_dynamic = _allowsRotation = _affectedByGravity = YES;
		_linearDamping = _angularDamping = 0.1f;
		_category = _collision = _field = UINT32_MAX;
		_velocity.SetZero();
		_joints = [NSMutableArray array];
		_shapeScale = (SKVec2){ 1, 1 };
	}
	return self;
}

- (void)dealloc { CGPathRelease(_path); }

- (instancetype)_circle:(CGFloat)r center:(CGPoint)c
{
	if (!isfinite((float)r) || !vec(c).IsValid()) return nil;
	_type = Circle, _p0 = c, _radius = r;
	_shapes.push_back(Shape{ Circle, { { (float)(c.x * perMetre), (float)(c.y * perMetre) } }, (float)(r * perMetre) });
	return self;
}

- (instancetype)_rectangle:(CGSize)s center:(CGPoint)c
{
	float x = (float)(c.x * perMetre), y = (float)(c.y * perMetre), w = fabsf((float)(s.width / 2 * perMetre)), h = fabsf((float)(s.height / 2 * perMetre));
	if (!(w > 0 && h > 0) || !isfinite(w) || !isfinite(h)) return nil;
	_type = Rectangle, _p0 = c, _size = s;
	_shapes.push_back(Shape{ Rectangle, { { x - w, y - h }, { x + w, y - h }, { x + w, y + h }, { x - w, y + h } } });
	return self;
}

- (instancetype)_edge:(CGPoint)a to:(CGPoint)b
{
	_type = Edge, _moving = b2_kinematicBody, _p0 = a, _p1 = b;
	b2Vec2 p = vec(a), q = vec(b);
	if (!p.IsValid() || !q.IsValid()) return nil;
	_shapes.push_back(Shape{ Edge, { { p.x, p.y }, { q.x, q.y } } });
	return self;
}

static CGPathRef pathOf(const std::vector<SKPoint2> &points)
{
	CGMutablePathRef path = CGPathCreateMutable();
	for (size_t i = 0; i < points.size(); i++) {
		if (i) CGPathAddLineToPoint(path, NULL, points[i].x, points[i].y);
		else CGPathMoveToPoint(path, NULL, points[i].x, points[i].y);
	}
	return path;
}

- (instancetype)_edges:(CGPathRef)path loop:(BOOL)loop
{
	_type = loop ? EdgeLoop : EdgeChain, _moving = b2_kinematicBody;
	std::vector<SKPoint2> all = flat(path, 10, 10), p = clean(all);
	_path = pathOf(all);
	if (p.size() >= (loop ? 3u : 2u)) _shapes.push_back(Shape{ _type, p });
	return self;
}

/* A polygon that may go in is several that don't, and one with many corners several with fewer. */
- (instancetype)_outline:(const std::vector<SKPoint2> &)outline
{
	std::vector<SKPoint2> p = clean(outline);
	for (std::vector<SKPoint2> &piece : SKConvexPieces(p, b2_maxPolygonVertices)) {
		Shape s{ ConvexPolygon, piece };
		if (s.area(1, 1) > 0) _shapes.push_back(s);
	}
	if (_shapes.empty()) {
		NSLog(@"PhysicsBody: Could not create physics body.");
		return nil;
	}
	_type = _shapes.size() == 1 ? ConvexPolygon : Compound;
	if (_type == ConvexPolygon) _path = pathOf(outline);
	return self;
}

+ (SKPhysicsBody *)bodyWithCircleOfRadius:(CGFloat)r { return [[[self alloc] init] _circle:r center:CGPointZero]; }
+ (SKPhysicsBody *)bodyWithCircleOfRadius:(CGFloat)r center:(CGPoint)c { return [[[self alloc] init] _circle:r center:c]; }
+ (SKPhysicsBody *)bodyWithRectangleOfSize:(CGSize)s { return [[[self alloc] init] _rectangle:s center:CGPointZero]; }
+ (SKPhysicsBody *)bodyWithRectangleOfSize:(CGSize)s center:(CGPoint)c { return [[[self alloc] init] _rectangle:s center:c]; }
+ (SKPhysicsBody *)bodyWithEdgeFromPoint:(CGPoint)a toPoint:(CGPoint)b { return [[[self alloc] init] _edge:a to:b]; }
+ (SKPhysicsBody *)bodyWithEdgeChainFromPath:(CGPathRef)path { return [[[self alloc] init] _edges:path loop:NO]; }
+ (SKPhysicsBody *)bodyWithEdgeLoopFromPath:(CGPathRef)path { return [[[self alloc] init] _edges:path loop:YES]; }
+ (SKPhysicsBody *)bodyWithEdgeLoopFromRect:(CGRect)rect
{
	CGPathRef path = CGPathCreateWithRect(rect, NULL);
	SKPhysicsBody *b = [self bodyWithEdgeLoopFromPath:path];
	CGPathRelease(path);
	return b;
}

+ (SKPhysicsBody *)bodyWithPolygonFromPath:(CGPathRef)path
{
	CGPoint middle;
	double radius;
	if (path && isCircle(path, &middle, &radius)) return [self bodyWithCircleOfRadius:radius center:middle];
	return [[[self alloc] init] _outline:SKSimplified(flat(path, 0, 15), 1)];
}

+ (SKPhysicsBody *)bodyWithBodies:(NSArray<SKPhysicsBody *> *)bodies
{
	SKPhysicsBody *all = [[self alloc] init];
	all->_type = Compound;
	for (SKPhysicsBody *b in bodies) all->_shapes.insert(all->_shapes.end(), b->_shapes.begin(), b->_shapes.end());
	return all;
}

+ (SKPhysicsBody *)bodyWithTexture:(SKTexture *)texture size:(CGSize)size { return [self bodyWithTexture:texture alphaThreshold:0 size:size]; }

+ (SKPhysicsBody *)bodyWithTexture:(SKTexture *)texture alphaThreshold:(float)threshold size:(CGSize)size
{
	_SKPixels *p = [texture _pixels];
	if (p == nil || !(size.width > 0 && size.height > 0)) return nil;
	/* (the part of the picture that the texture is; its rows go down, and the outline's up) */
	CGRect part = texture.textureRect;
	int x = (int)lround(part.origin.x * p->width), w = MAX(1, (int)lround(part.size.width * p->width));
	int h = MAX(1, (int)lround(part.size.height * p->height)), y = p->height - h - (int)lround(part.origin.y * p->height);
	std::vector<uint8_t> in((size_t)w * h);
	for (int j = 0; j < h; j++)
		for (int i = 0; i < w; i++)
			if (x + i >= 0 && x + i < p->width && y + j >= 0 && y + j < p->height)
				in[(size_t)(h - 1 - j) * w + i] = p->data[((size_t)(y + j) * p->width + x + i) * 4 + 3] > threshold * 255;
	std::vector<SKPoint2> outline = SKOutline(in, w, h);
	for (SKPoint2 &q : outline) q = { (float)((q.x / w - 0.5) * size.width), (float)((q.y / h - 0.5) * size.height) };
	return [[[self alloc] init] _outline:SKSimplified(outline, 1)];
}

- (id)copyWithZone:(NSZone *)zone
{
	SKPhysicsBody *b = [[self.class allocWithZone:zone] init];
	[self _save];
	b->_type = _type, b->_moving = _moving, b->_dynamic = _dynamic, b->_pinned = _pinned, b->_allowsRotation = _allowsRotation;
	b->_precise = _precise, b->_affectedByGravity = _affectedByGravity, b->_resting = _resting, b->_charge = _charge;
	b->_linearDamping = _linearDamping, b->_angularDamping = _angularDamping;
	b->_category = _category, b->_collision = _collision, b->_contactTest = _contactTest, b->_field = _field;
	b->_velocity = _velocity, b->_angularVelocity = _angularVelocity, b->_shapes = _shapes;
	b->_p0 = _p0, b->_p1 = _p1, b->_size = _size, b->_radius = _radius, b->_path = _path ? CGPathRetain(_path) : NULL;
	return b;
}

- (NSString *)description { return [NSString stringWithFormat:@"<SKPhysicsBody> type:<%@> representedObject:[%@]", typeNames[_type], _node]; }

/* --- in a world --- */

/* What Box2D knows better, kept for when it's gone. */
- (void)_save
{
	if (_body == NULL) return;
	_velocity = _body->GetLinearVelocity(), _angularVelocity = _body->GetAngularVelocity();
	_resting = !_body->IsAwake();
}

- (void)_makeFixtures
{
	while (b2Fixture *f = _body->GetFixtureList()) _body->DestroyFixture(f);
	for (const Shape &s : _shapes) {
		std::unique_ptr<b2Shape> shape = s.made(_shapeScale.x, _shapeScale.y);
		b2FixtureDef def;
		def.shape = shape.get();
		def.density = s.density, def.friction = s.friction, def.restitution = s.restitution;
		def.filter.categoryBits = _category, def.filter.maskBits = _collision;
		if (s.type == Circle || s.type >= Edge || s.area(_shapeScale.x, _shapeScale.y) > 0) _body->CreateFixture(&def);
	}
}

- (SKVec2)_scaleNow
{
	SKNode *node = _node;
	if (node == nil) return (SKVec2){ 1, 1 };
	SKVec2 s = [node _worldScale];
	return (SKVec2){ node->_bodyScale.x != 0 ? s.x / node->_bodyScale.x : 0, node->_bodyScale.y != 0 ? s.y / node->_bodyScale.y : 0 };
}

- (CGPoint)_placeNow
{
	CGAffineTransform t = [_node _worldTransform];
	return CGPointMake(t.tx, t.ty);
}

- (void)_makeIn:(SKPhysicsWorld *)world
{
	_world = world;
	_shapeScale = [self _scaleNow];
	_place = [self _placeNow];
	_angle = [_node _worldAngle];
	b2BodyDef def;
	def.type = _dynamic ? _moving : b2_staticBody;
	def.position = vec(_place);
	def.angle = (float)_angle;
	def.linearVelocity = _velocity, def.angularVelocity = _angularVelocity;
	def.linearDamping = _linearDamping, def.angularDamping = _angularDamping;
	def.fixedRotation = !(_pinned || _allowsRotation);
	def.bullet = _precise;
	def.userData = (__bridge void *)self;
	_body = world->_b2->CreateBody(&def);
	[self _makeFixtures];
}

- (void)_unmake
{
	if (_body == NULL) return;
	_body->GetWorld()->DestroyBody(_body);
	_body = NULL, _world = nil; /* (what it goes on with elsewhere is the speed that it was given, not the one it had) */
}

/* The node was moved, turned or resized by someone else since. */
- (void)_followNode
{
	if (_node == nil) return;
	SKVec2 s = [self _scaleNow];
	if (s.x != _shapeScale.x || s.y != _shapeScale.y) {
		_shapeScale = s;
		[self _makeFixtures];
	}
	CGPoint p = [self _placeNow];
	double a = [_node _worldAngle];
	if (CGPointEqualToPoint(p, _place) && a == _angle) return;
	b2Vec2 at = CGPointEqualToPoint(p, _place) ? _body->GetPosition() : vec(p);
	float angle = a == _angle ? _body->GetAngle() : (float)a;
	_body->SetTransform(at, angle);
	_body->SetAwake(true);
	_place = p, _angle = a;
}

- (void)_moveNode
{
	SKNode *node = _node;
	if (node == nil || _body == NULL || _body->GetType() == b2_staticBody) return;
	CGPoint p = point(_body->GetPosition());
	SKNode *parent = node->_parent;
	if (parent && ![parent isKindOfClass:SKScene.class]) {
		CGAffineTransform t = [parent _worldTransform];
		if (fabs(t.a * t.d - t.b * t.c) < 1e-12) return;
		p = CGPointApplyAffineTransform(p, CGAffineTransformInvert(t));
		node.zRotation = remainder(_body->GetAngle() - [parent _worldAngle], 2 * M_PI);
	} else {
		node.zRotation = remainder(_body->GetAngle(), 2 * M_PI);
	}
	node.position = p;
	_place = [self _placeNow], _angle = [node _worldAngle];
}

/* --- properties --- */

- (BOOL)isDynamic { return _dynamic; }
- (void)setDynamic:(BOOL)d
{
	_dynamic = d;
	if (_body) _body->SetType(d ? _moving : b2_staticBody);
}
- (BOOL)usesPreciseCollisionDetection { return _precise; }
- (void)setUsesPreciseCollisionDetection:(BOOL)p
{
	_precise = p;
	if (_body) _body->SetBullet(p);
}
- (void)_fixRotation
{
	if (_body) _body->SetFixedRotation(!(_pinned || _allowsRotation));
}
- (BOOL)allowsRotation { return _allowsRotation; }
- (void)setAllowsRotation:(BOOL)a { _allowsRotation = a, [self _fixRotation]; }
- (BOOL)pinned { return _pinned; }
- (void)setPinned:(BOOL)p { _pinned = p, [self _fixRotation]; }
- (BOOL)isResting { return _body ? !_body->IsAwake() : _resting; }
- (void)setResting:(BOOL)r
{
	_resting = r;
	if (_body) _body->SetAwake(!r);
}
- (CGFloat)friction { return _shapes.empty() ? 0 : _shapes[0].friction; }
- (void)setFriction:(CGFloat)v
{
	for (Shape &s : _shapes) s.friction = (float)v;
	if (_body) for (b2Fixture *f = _body->GetFixtureList(); f; f = f->GetNext()) f->SetFriction((float)v);
}
- (CGFloat)restitution { return _shapes.empty() ? 0 : _shapes[0].restitution; }
- (void)setRestitution:(CGFloat)v
{
	for (Shape &s : _shapes) s.restitution = (float)v;
	if (_body) for (b2Fixture *f = _body->GetFixtureList(); f; f = f->GetNext()) f->SetRestitution((float)v);
}
- (CGFloat)charge { return _charge; }
- (void)setCharge:(CGFloat)c { if (isfinite(c)) _charge = (float)c; }
- (CGFloat)linearDamping { return _linearDamping; }
- (void)setLinearDamping:(CGFloat)d
{
	_linearDamping = (float)d;
	if (_body) _body->SetLinearDamping(_linearDamping);
}
- (CGFloat)angularDamping { return _angularDamping; }
- (void)setAngularDamping:(CGFloat)d
{
	_angularDamping = (float)d;
	if (_body) _body->SetAngularDamping(_angularDamping);
}
- (CGFloat)density { return _shapes.empty() ? 0 : _shapes[0].density; }
- (void)setDensity:(CGFloat)d
{
	if (!isfinite((float)d)) return;
	for (Shape &s : _shapes) s.density = (float)d;
	if (_body == NULL) return;
	for (b2Fixture *f = _body->GetFixtureList(); f; f = f->GetNext()) f->SetDensity((float)d);
	_body->ResetMassData();
}
- (CGFloat)mass
{
	float all = 0;
	SKVec2 scale = _body ? _shapeScale : (SKVec2){ 1, 1 };
	for (const Shape &s : _shapes) all += s.density * s.area(scale.x, scale.y);
	return all;
}
- (void)setMass:(CGFloat)m
{
	double now = self.mass;
	m = fabs(m);
	if (now > 0) self.density = m * (self.density / now);
}
- (CGFloat)area { return self.density == 0 ? 0 : self.mass / self.density; }
- (BOOL)affectedByGravity { return _affectedByGravity; }
- (void)setAffectedByGravity:(BOOL)a { _affectedByGravity = a; }
- (uint32_t)fieldBitMask { return _field; }
- (void)setFieldBitMask:(uint32_t)m { _field = m; }
- (uint32_t)categoryBitMask { return _category; }
- (void)setCategoryBitMask:(uint32_t)m { _category = m, [self _refilter]; }
- (uint32_t)collisionBitMask { return _collision; }
- (void)setCollisionBitMask:(uint32_t)m { _collision = m, [self _refilter]; }
- (uint32_t)contactTestBitMask { return _contactTest; }
- (void)setContactTestBitMask:(uint32_t)m { _contactTest = m, [self _refilter]; }
- (void)_refilter
{
	if (_body == NULL) return;
	b2Filter filter;
	filter.categoryBits = _category, filter.maskBits = _collision;
	for (b2Fixture *f = _body->GetFixtureList(); f; f = f->GetNext()) f->SetFilterData(filter);
}

- (NSArray<SKPhysicsJoint *> *)joints { return [_joints copy]; }

- (CGVector)velocity { return vector(_body ? _body->GetLinearVelocity() : _velocity); }
- (void)setVelocity:(CGVector)v
{
	b2Vec2 to = vec(v);
	if (!to.IsValid()) return;
	_velocity = to;
	if (_body) _body->SetLinearVelocity(to);
}
- (CGFloat)angularVelocity { return _body ? _body->GetAngularVelocity() : _angularVelocity; }
- (void)setAngularVelocity:(CGFloat)w
{
	if (!isfinite((float)w)) return;
	_angularVelocity = (float)w;
	if (_body) _body->SetAngularVelocity((float)w);
}

/* (outside a world there is nothing to push) */
- (void)applyForce:(CGVector)f { if (_body && vec(f).IsValid()) _body->ApplyForceToCenter(vec(f), true); }
- (void)applyForce:(CGVector)f atPoint:(CGPoint)p { if (_body && vec(f).IsValid() && vec(p).IsValid()) _body->ApplyForce(vec(f), vec(p), true); }
- (void)applyTorque:(CGFloat)t { if (_body && isfinite((float)t)) _body->ApplyTorque((float)t, true); }
- (void)applyImpulse:(CGVector)i { if (_body && vec(i).IsValid()) _body->ApplyLinearImpulse(vec(i), _body->GetWorldCenter(), true); }
- (void)applyImpulse:(CGVector)i atPoint:(CGPoint)p { if (_body && vec(i).IsValid() && vec(p).IsValid()) _body->ApplyLinearImpulse(vec(i), vec(p), true); }
- (void)applyAngularImpulse:(CGFloat)i { if (_body && isfinite((float)i)) _body->ApplyAngularImpulse((float)i, true); }

- (NSArray<SKPhysicsBody *> *)allContactedBodies
{
	NSMutableArray *all = [NSMutableArray array];
	if (_body)
		for (b2ContactEdge *e = _body->GetContactList(); e; e = e->next)
			if (e->contact->IsTouching()) [all addObject:(__bridge id)e->other->GetUserData()];
	return all;
}

/* --- coding, with macOS's keys --- */

- (void)encodeWithCoder:(NSCoder *)c
{
	[c encodeInteger:_type forKey:@"_shapeType"];
	[c encodeDouble:_type == Rectangle ? rectangleSkin : skin forKey:@"_edgeRadius"];
	if (_type == Circle || _type == Rectangle || _type == Edge) [c encodePoint:_p0 forKey:@"_p0"];
	if (_type == Circle) [c encodeDouble:_radius forKey:@"_radius"];
	if (_type == Rectangle) [c encodeSize:_size forKey:@"_size"];
	if (_type == Edge) [c encodePoint:_p1 forKey:@"_p1"];
	if (_type == ConvexPolygon || _type == EdgeChain || _type == EdgeLoop) SKEncodePathAs(c, @"_path", _path, 1);
	if (_type == Compound) {
		/* a circle's radius is in points, a polygon's path in metres */
		__block int next = 0, count = 0;
		NSString * (^key)(void) = ^{ return [NSString stringWithFormat:@"$%d", next++]; };
		for (const Shape &s : _shapes) {
			if (s.type == Circle) {
				[c encodeObject:@"circle" forKey:key()];
				[c encodePoint:NSMakePoint(s.radius * metre, 0) forKey:key()];
				[c encodePoint:NSMakePoint(s.points[0].x * metre, s.points[0].y * metre) forKey:key()];
			} else if (s.type == Rectangle || s.type == ConvexPolygon) {
				[c encodeObject:@"polygon" forKey:key()];
				CGPathRef path = pathOf(s.points);
				SKEncodePathAs(c, key(), path, 1);
				CGPathRelease(path);
			} else {
				continue;
			}
			count++;
		}
		[c encodeInteger:count forKey:@"_compoundBodyCount"];
	}
	[c encodeBool:_dynamic forKey:@"dynamic"];
	[c encodeBool:_pinned forKey:@"pinned"];
	[c encodeBool:_allowsRotation forKey:@"allowRotation"];
	[c encodeBool:_precise forKey:@"needsContinuousCollsionDetection"];
	[c encodeBool:_affectedByGravity forKey:@"affectedByGravity"];
	[c encodeDouble:self.density forKey:@"density"];
	[c encodeDouble:self.friction forKey:@"friction"];
	[c encodeDouble:self.restitution forKey:@"restitution"];
	[c encodeDouble:_charge forKey:@"charge"];
	[c encodeDouble:_linearDamping forKey:@"linearDamping"];
	[c encodeDouble:_angularDamping forKey:@"angularDamping"];
	[c encodeInt32:(int32_t)_category forKey:@"categoryBitMask"];
	[c encodeInt32:(int32_t)_collision forKey:@"collisionBitMask"];
	[c encodeInt32:(int32_t)_contactTest forKey:@"intersectionTestBitMask"];
	[c encodeInt32:(int32_t)_field forKey:@"fieldBitMask"];
	[c encodePoint:NSMakePoint(self.velocity.dx, self.velocity.dy) forKey:@"linearVelocity"];
	[c encodeDouble:self.angularVelocity forKey:@"angularVelocity"];
}

static std::vector<SKPoint2> decodePoints(NSCoder *c, NSString *key)
{
	CGPathRef path = SKDecodePathAs(c, key, 1);
	std::vector<SKPoint2> points = flat(path, 0, 15);
	CGPathRelease(path);
	return points;
}

- (instancetype)initWithCoder:(NSCoder *)c
{
	if ((self = [self init])) {
		CGPoint p0 = [c decodePointForKey:@"_p0"];
		NSInteger type = [c decodeIntegerForKey:@"_shapeType"];
		if (type == Circle) {
			if ([self _circle:[c decodeDoubleForKey:@"_radius"] center:p0] == nil) return nil;
		} else if (type == Rectangle) {
			if ([self _rectangle:[c decodeSizeForKey:@"_size"] center:p0] == nil) return nil;
		} else if (type == Edge) {
			if ([self _edge:p0 to:[c decodePointForKey:@"_p1"]] == nil) return nil;
		} else if (type == ConvexPolygon) {
			if ([self _outline:decodePoints(c, @"_path")] == nil) return nil;
		} else if (type == EdgeChain || type == EdgeLoop) {
			CGPathRef path = SKDecodePathAs(c, @"_path", 1);
			[self _edges:path loop:type == EdgeLoop];
			CGPathRelease(path);
		} else if (type == Compound) {
			_type = Compound;
			NSInteger count = MIN([c decodeIntegerForKey:@"_compoundBodyCount"], 100000);
			int next = 0;
			for (NSInteger i = 0; i < count; i++) {
				NSString *kind = [c decodeObjectOfClass:NSString.class forKey:[NSString stringWithFormat:@"$%d", next++]];
				if ([kind isEqual:@"circle"]) {
					float r = (float)([c decodePointForKey:[NSString stringWithFormat:@"$%d", next]].x * perMetre);
					CGPoint at = [c decodePointForKey:[NSString stringWithFormat:@"$%d", next + 1]];
					next += 2;
					if (isfinite(r) && vec(at).IsValid()) _shapes.push_back(Shape{ Circle, { { (float)(at.x * perMetre), (float)(at.y * perMetre) } }, r });
				} else if ([kind isEqual:@"polygon"]) {
					Shape s{ ConvexPolygon, decodePoints(c, [NSString stringWithFormat:@"$%d", next++]) };
					if (s.points.size() > 3 && s.points.back().x == s.points[0].x && s.points.back().y == s.points[0].y) s.points.pop_back();
					if (s.points.size() >= 3 && s.points.size() <= b2_maxPolygonVertices && s.area(1, 1) > 0 && isfinite(s.area(1, 1))) _shapes.push_back(s);
				} else {
					break;
				}
			}
		}
		_dynamic = [c decodeBoolForKey:@"dynamic"];
		_pinned = [c decodeBoolForKey:@"pinned"];
		_allowsRotation = [c decodeBoolForKey:@"allowRotation"];
		_precise = [c decodeBoolForKey:@"needsContinuousCollsionDetection"];
		_affectedByGravity = [c decodeBoolForKey:@"affectedByGravity"];
		self.density = [c decodeDoubleForKey:@"density"];
		self.friction = [c decodeDoubleForKey:@"friction"];
		self.restitution = [c decodeDoubleForKey:@"restitution"];
		self.charge = [c decodeDoubleForKey:@"charge"];
		_linearDamping = (float)[c decodeDoubleForKey:@"linearDamping"];
		_angularDamping = (float)[c decodeDoubleForKey:@"angularDamping"];
		_category = (uint32_t)[c decodeInt32ForKey:@"categoryBitMask"];
		_collision = (uint32_t)[c decodeInt32ForKey:@"collisionBitMask"];
		_contactTest = (uint32_t)[c decodeInt32ForKey:@"intersectionTestBitMask"];
		_field = (uint32_t)[c decodeInt32ForKey:@"fieldBitMask"];
		NSPoint v = [c decodePointForKey:@"linearVelocity"];
		self.velocity = CGVectorMake(v.x, v.y);
		self.angularVelocity = [c decodeDoubleForKey:@"angularVelocity"];
	}
	return self;
}
@end

@implementation PKPhysicsBody
@end

/* --- contacts --- */

@implementation SKPhysicsContact
+ (instancetype)allocWithZone:(NSZone *)zone { return self == PKPhysicsContact.class ? [super allocWithZone:zone] : (id)[PKPhysicsContact allocWithZone:zone]; }
- (SKPhysicsBody *)bodyA { return _a; }
- (SKPhysicsBody *)bodyB { return _b; }
- (CGPoint)contactPoint { return _point; }
- (CGVector)contactNormal { return _normal; }
- (CGFloat)collisionImpulse { return _impulse; }
@end

@implementation PKPhysicsContact
@end

/* --- joints --- */

@implementation SKPhysicsJoint
+ (BOOL)supportsSecureCoding { return YES; }
- (b2Joint *)_makeIn:(b2World *)world { return NULL; }
- (SKPhysicsBody *)bodyA { return _a; }
- (SKPhysicsBody *)bodyB { return _b; }
- (void)setBodyA:(SKPhysicsBody *)b { _a = b; }
- (void)setBodyB:(SKPhysicsBody *)b { _b = b; }
/* (as macOS gives them: what the last step of 1/120 s took, in newton seconds, and nothing in points) */
- (CGVector)reactionForce
{
	b2Vec2 f = _joint ? _joint->GetReactionForce(1) : b2Vec2(0, 0);
	return CGVectorMake(f.x, f.y);
}
- (CGFloat)reactionTorque { return _joint ? _joint->GetReactionTorque(1) : 0; }
- (void)_awaken
{
	if (_joint) _joint->GetBodyA()->SetAwake(true), _joint->GetBodyB()->SetAwake(true);
}

- (void)encodeWithCoder:(NSCoder *)c
{
	[c encodeObject:_a forKey:@"_bodyA"];
	[c encodeObject:_b forKey:@"_bodyB"];
	[c encodeBool:_implicit forKey:@"_implicit"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
	if ((self = [super init])) {
		_a = [c decodeObjectOfClass:SKPhysicsBody.class forKey:@"_bodyA"];
		_b = [c decodeObjectOfClass:SKPhysicsBody.class forKey:@"_bodyB"];
		_implicit = [c decodeBoolForKey:@"_implicit"];
	}
	return self;
}
@end

/* A joint's public class, and what macOS's are instances of and call themselves in archives. */
#define JOINT(public, private)                                                                       \
	@interface private : public                                                                      \
	@end                                                                                             \
	@implementation public (Finch)                                                                   \
	+(instancetype)allocWithZone : (NSZone *)z { return self == private.class ? [super allocWithZone:z] : (id)[private allocWithZone:z]; } \
	@end                                                                                             \
	@implementation private                                                                          \
	@end

@implementation SKPhysicsJointPin {
	CGPoint _anchor;
	BOOL _limits;
	float _lower, _upper, _frictionTorque, _rotationSpeed;
}
+ (SKPhysicsJointPin *)jointWithBodyA:(SKPhysicsBody *)a bodyB:(SKPhysicsBody *)b anchor:(CGPoint)anchor
{
	SKPhysicsJointPin *j = [[self alloc] init];
	j->_a = a, j->_b = b, j->_anchor = anchor;
	return j;
}
- (b2Joint *)_makeIn:(b2World *)world
{
	b2RevoluteJointDef def;
	def.Initialize(_a->_body, _b->_body, vec(_anchor));
	def.enableLimit = _limits, def.lowerAngle = _lower, def.upperAngle = _upper;
	def.maxMotorTorque = _frictionTorque, def.motorSpeed = _rotationSpeed, def.enableMotor = _frictionTorque > 0;
	return world->CreateJoint(&def);
}
- (b2RevoluteJoint *)_revolute { return static_cast<b2RevoluteJoint *>(_joint); }
- (BOOL)shouldEnableLimits { return _limits; }
- (void)setShouldEnableLimits:(BOOL)l
{
	_limits = l;
	if (_joint) self._revolute->EnableLimit(l);
}
- (void)_limit
{
	if (_joint) self._revolute->SetLimits(MIN(_lower, _upper), MAX(_lower, _upper));
}
- (CGFloat)lowerAngleLimit { return _lower; }
- (void)setLowerAngleLimit:(CGFloat)a { _lower = (float)a, [self _limit]; }
- (CGFloat)upperAngleLimit { return _upper; }
- (void)setUpperAngleLimit:(CGFloat)a { _upper = (float)a, [self _limit]; }
- (CGFloat)frictionTorque { return _frictionTorque; }
- (void)setFrictionTorque:(CGFloat)t
{
	_frictionTorque = (float)t;
	if (_joint) self._revolute->SetMaxMotorTorque(_frictionTorque), self._revolute->EnableMotor(_frictionTorque > 0);
}
- (CGFloat)rotationSpeed { return _rotationSpeed; }
- (void)setRotationSpeed:(CGFloat)s
{
	_rotationSpeed = (float)s;
	if (_joint) self._revolute->SetMotorSpeed(_rotationSpeed);
}
- (void)encodeWithCoder:(NSCoder *)c
{
	[super encodeWithCoder:c];
	[c encodePoint:_anchor forKey:@"_anchor"];
	[c encodeBool:_limits forKey:@"enableLimits"];
	[c encodeDouble:_lower forKey:@"lowerAngleLimit"];
	[c encodeDouble:_upper forKey:@"upperAngleLimit"];
	[c encodeDouble:_frictionTorque forKey:@"frictionTorque"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
	if ((self = [super initWithCoder:c])) {
		_anchor = [c decodePointForKey:@"_anchor"];
		_limits = [c decodeBoolForKey:@"enableLimits"];
		_lower = (float)[c decodeDoubleForKey:@"lowerAngleLimit"];
		_upper = (float)[c decodeDoubleForKey:@"upperAngleLimit"];
		_frictionTorque = (float)[c decodeDoubleForKey:@"frictionTorque"];
	}
	return self;
}
@end
JOINT(SKPhysicsJointPin, PKPhysicsJointRevolute)

@implementation SKPhysicsJointFixed {
	CGPoint _anchor;
}
+ (SKPhysicsJointFixed *)jointWithBodyA:(SKPhysicsBody *)a bodyB:(SKPhysicsBody *)b anchor:(CGPoint)anchor
{
	SKPhysicsJointFixed *j = [[self alloc] init];
	j->_a = a, j->_b = b, j->_anchor = anchor;
	return j;
}
- (b2Joint *)_makeIn:(b2World *)world
{
	b2WeldJointDef def;
	def.Initialize(_a->_body, _b->_body, vec(_anchor));
	return world->CreateJoint(&def);
}
- (void)encodeWithCoder:(NSCoder *)c
{
	[super encodeWithCoder:c];
	[c encodePoint:_anchor forKey:@"_anchor"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
	if ((self = [super initWithCoder:c])) _anchor = [c decodePointForKey:@"_anchor"];
	return self;
}
@end
JOINT(SKPhysicsJointFixed, PKPhysicsJointWeld)

@implementation SKPhysicsJointSpring {
	CGPoint _anchorA, _anchorB;
	float _damping, _frequency;
}
+ (SKPhysicsJointSpring *)jointWithBodyA:(SKPhysicsBody *)a bodyB:(SKPhysicsBody *)b anchorA:(CGPoint)p anchorB:(CGPoint)q
{
	SKPhysicsJointSpring *j = [[self alloc] init];
	j->_a = a, j->_b = b, j->_anchorA = p, j->_anchorB = q;
	return j;
}
- (b2Joint *)_makeIn:(b2World *)world
{
	b2DistanceJointDef def;
	def.Initialize(_a->_body, _b->_body, vec(_anchorA), vec(_anchorB));
	def.frequencyHz = _frequency, def.dampingRatio = _damping;
	return world->CreateJoint(&def);
}
- (CGFloat)damping { return _damping; }
- (void)setDamping:(CGFloat)d
{
	_damping = (float)d;
	if (_joint) static_cast<b2DistanceJoint *>(_joint)->SetDampingRatio(_damping);
}
- (CGFloat)frequency { return _frequency; }
- (void)setFrequency:(CGFloat)f
{
	_frequency = (float)f;
	if (_joint) static_cast<b2DistanceJoint *>(_joint)->SetFrequency(_frequency);
}
- (void)encodeWithCoder:(NSCoder *)c
{
	[super encodeWithCoder:c];
	[c encodePoint:_anchorA forKey:@"_anchorA"];
	[c encodePoint:_anchorB forKey:@"_anchorB"];
	[c encodeDouble:_damping forKey:@"damping"];
	[c encodeDouble:_frequency forKey:@"frequency"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
	if ((self = [super initWithCoder:c])) {
		_anchorA = [c decodePointForKey:@"_anchorA"], _anchorB = [c decodePointForKey:@"_anchorB"];
		_damping = (float)[c decodeDoubleForKey:@"damping"], _frequency = (float)[c decodeDoubleForKey:@"frequency"];
	}
	return self;
}
@end
JOINT(SKPhysicsJointSpring, PKPhysicsJointDistance)

@implementation SKPhysicsJointSliding {
	CGPoint _anchor;
	CGVector _axis;
	BOOL _limits;
	float _lower, _upper; /* metres */
}
+ (SKPhysicsJointSliding *)jointWithBodyA:(SKPhysicsBody *)a bodyB:(SKPhysicsBody *)b anchor:(CGPoint)anchor axis:(CGVector)axis
{
	SKPhysicsJointSliding *j = [[self alloc] init];
	j->_a = a, j->_b = b, j->_anchor = anchor, j->_axis = axis;
	return j;
}
- (b2Joint *)_makeIn:(b2World *)world
{
	b2PrismaticJointDef def;
	def.Initialize(_a->_body, _b->_body, vec(_anchor), b2Vec2((float)_axis.dx, (float)_axis.dy));
	def.enableLimit = _limits, def.lowerTranslation = _lower, def.upperTranslation = _upper;
	return world->CreateJoint(&def);
}
- (b2PrismaticJoint *)_prismatic { return static_cast<b2PrismaticJoint *>(_joint); }
- (BOOL)shouldEnableLimits { return _limits; }
- (void)setShouldEnableLimits:(BOOL)l
{
	_limits = l;
	if (_joint) self._prismatic->EnableLimit(l);
}
- (void)_limit
{
	if (_joint) self._prismatic->SetLimits(MIN(_lower, _upper), MAX(_lower, _upper));
}
- (CGFloat)lowerDistanceLimit { return _lower * metre; }
- (void)setLowerDistanceLimit:(CGFloat)d { _lower = (float)(d * perMetre), [self _limit]; }
- (CGFloat)upperDistanceLimit { return _upper * metre; }
- (void)setUpperDistanceLimit:(CGFloat)d { _upper = (float)(d * perMetre), [self _limit]; }
- (void)encodeWithCoder:(NSCoder *)c
{
	[super encodeWithCoder:c];
	[c encodePoint:_anchor forKey:@"_anchor"];
	[c encodePoint:NSMakePoint(_axis.dx, _axis.dy) forKey:@"_axis"];
	[c encodeBool:_limits forKey:@"enableLimits"];
	[c encodeDouble:self.lowerDistanceLimit forKey:@"lowerDistanceLimit"];
	[c encodeDouble:self.upperDistanceLimit forKey:@"upperDistanceLimit"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
	if ((self = [super initWithCoder:c])) {
		_anchor = [c decodePointForKey:@"_anchor"];
		NSPoint axis = [c decodePointForKey:@"_axis"];
		_axis = CGVectorMake(axis.x, axis.y);
		_limits = [c decodeBoolForKey:@"enableLimits"];
		_lower = (float)([c decodeDoubleForKey:@"lowerDistanceLimit"] * perMetre);
		_upper = (float)([c decodeDoubleForKey:@"upperDistanceLimit"] * perMetre);
	}
	return self;
}
@end
JOINT(SKPhysicsJointSliding, PKPhysicsJointPrismatic)

@implementation SKPhysicsJointLimit {
	CGPoint _anchorA, _anchorB;
	float _maxLength; /* metres */
}
+ (SKPhysicsJointLimit *)jointWithBodyA:(SKPhysicsBody *)a bodyB:(SKPhysicsBody *)b anchorA:(CGPoint)p anchorB:(CGPoint)q
{
	SKPhysicsJointLimit *j = [[self alloc] init];
	j->_a = a, j->_b = b, j->_anchorA = p, j->_anchorB = q;
	j->_maxLength = (vec(q) - vec(p)).Length();
	return j;
}
- (b2Joint *)_makeIn:(b2World *)world
{
	b2RopeJointDef def;
	def.bodyA = _a->_body, def.bodyB = _b->_body;
	def.localAnchorA = _a->_body->GetLocalPoint(vec(_anchorA)), def.localAnchorB = _b->_body->GetLocalPoint(vec(_anchorB));
	def.maxLength = _maxLength;
	return world->CreateJoint(&def);
}
- (CGFloat)maxLength { return _maxLength * metre; }
- (void)setMaxLength:(CGFloat)l
{
	_maxLength = (float)(l * perMetre);
	if (_joint) static_cast<b2RopeJoint *>(_joint)->SetMaxLength(_maxLength);
}
- (void)encodeWithCoder:(NSCoder *)c
{
	[super encodeWithCoder:c];
	[c encodePoint:_anchorA forKey:@"_anchorA"];
	[c encodePoint:_anchorB forKey:@"_anchorB"];
	[c encodeDouble:self.maxLength forKey:@"maxLength"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
	if ((self = [super initWithCoder:c])) {
		_anchorA = [c decodePointForKey:@"_anchorA"], _anchorB = [c decodePointForKey:@"_anchorB"];
		_maxLength = (float)([c decodeDoubleForKey:@"maxLength"] * perMetre);
	}
	return self;
}
@end
JOINT(SKPhysicsJointLimit, PKPhysicsJointRope)

/* --- the world --- */

@implementation SKPhysicsWorld
@synthesize contactDelegate = _contactDelegate;

+ (instancetype)allocWithZone:(NSZone *)zone { return self == PKPhysicsWorld.class ? [super allocWithZone:zone] : (id)[PKPhysicsWorld allocWithZone:zone]; }
+ (BOOL)supportsSecureCoding { return YES; }

- (void)_setUp
{
	_late = [NSMutableArray array];
	_bodies = [NSMutableArray array], _joints = [NSMutableArray array], _fields = [NSMutableArray array];
	_gravity = CGVectorMake(0, -9.8);
	_speed = 1;
	_b2 = std::make_unique<b2World>(b2Vec2(0, 0));
	_b2->SetAutoClearForces(false);
	_listener = std::make_unique<Listener>();
	_listener->world = self;
	_b2->SetContactListener(_listener.get());
	_b2->SetContactFilter(_listener.get());
	_b2->SetBodyForces(_listener.get());
}

- (instancetype)init
{
	if ((self = [super init])) {
		[self _setUp];
		[self _makeGround:[SKPhysicsBody bodyWithCircleOfRadius:1]];
	}
	return self;
}

- (void)_makeGround:(SKPhysicsBody *)body
{
	_ground = body;
	_ground.dynamic = NO;
	_ground.categoryBitMask = 0;
	[self _addBody:_ground];
}

- (void)dealloc
{
	for (SKPhysicsJoint *j in _joints) j->_joint = NULL, j->_world = nil;
	for (SKPhysicsBody *b in _bodies) [b->_joints removeAllObjects], b->_pin = nil;
	for (SKPhysicsBody *b in _bodies) {
		[b _save];
		b->_body = NULL, b->_world = nil;
	}
}

- (NSArray *)bodies { return [_bodies copy]; }

/* Box2D can't have bodies and joints come and go while it steps. */
- (BOOL)_later:(void (^)(void))what
{
	if (!_b2->IsLocked()) return NO;
	[_late addObject:what];
	return YES;
}

- (void)_addBody:(SKPhysicsBody *)body
{
	if ([self _later:^{ [self _addBody:body]; }]) return;
	if (body->_world == self) return;
	if (body->_world) [body->_world _removeBody:body];
	[body _makeIn:self];
	[_bodies addObject:body];
	/* (joints that an archive brought wait for both their bodies) */
	for (SKPhysicsJoint *j in _joints)
		if (j->_joint == NULL && (j->_a == body || j->_b == body)) [self _make:j];
}

- (void)_setBounce:(float)least { _b2->SetVelocityThreshold(least); }

- (void)_removeBody:(SKPhysicsBody *)body
{
	if ([self _later:^{ [self _removeBody:body]; }]) return;
	if (body->_world != self) return;
	for (SKPhysicsJoint *j in [_joints copy])
		if (j->_a == body || j->_b == body) [self removeJoint:j];
	[body _unmake];
	[_bodies removeObjectIdenticalTo:body];
}

- (void)_addField:(SKFieldNode *)field
{
	if ([_fields indexOfObjectIdenticalTo:field] == NSNotFound) [_fields addObject:field];
}
- (NSArray<SKFieldNode *> *)_fields { return _fields; }
- (void)_removeField:(SKFieldNode *)field { [_fields removeObjectIdenticalTo:field]; }

- (void)_make:(SKPhysicsJoint *)j
{
	if (j->_a == nil || j->_b == nil || j->_a == j->_b || j->_a->_world != self || j->_b->_world != self) return;
	j->_joint = [j _makeIn:_b2.get()];
	if (j->_implicit) return;
	[j->_a->_joints addObject:j];
	[j->_b->_joints addObject:j];
}

- (void)addJoint:(SKPhysicsJoint *)joint
{
	if (joint == nil || [self _later:^{ [self addJoint:joint]; }]) return;
	if (joint->_world) [NSException raise:@"Cant add joint" format:@"Cant add joint %@, already exists in a world", joint];
	for (SKPhysicsBody *b in _bodies) [b _followNode];
	[_joints addObject:joint];
	joint->_world = self;
	[self _make:joint];
}

- (void)removeJoint:(SKPhysicsJoint *)joint
{
	if (joint == nil || joint->_world != self || [self _later:^{ [self removeJoint:joint]; }]) return;
	if (joint->_joint) _b2->DestroyJoint(joint->_joint);
	joint->_joint = NULL, joint->_world = nil;
	for (SKPhysicsBody *b in @[ joint->_a ?: (id)NSNull.null, joint->_b ?: (id)NSNull.null ]) {
		if (![b isKindOfClass:SKPhysicsBody.class]) continue;
		[b->_joints removeObjectIdenticalTo:joint];
		if (b->_pin == joint) b->_pin = nil;
	}
	[_joints removeObjectIdenticalTo:joint];
}

- (void)removeAllJoints
{
	for (SKPhysicsJoint *j in [_joints copy]) [self removeJoint:j];
}

- (CGVector)gravity { return _gravity; }
- (void)setGravity:(CGVector)g
{
	_gravity = g;
	for (SKPhysicsBody *b in _bodies)
		if (b->_dynamic && b->_body) b->_body->SetAwake(true);
}
- (CGFloat)speed { return _speed; }
- (void)setSpeed:(CGFloat)s { _speed = (float)s; }

/* A pinned body turns around its place on its parent's body, or on the scene; one that doesn't turn either is held whole. */
- (void)_pin:(SKPhysicsBody *)b
{
	Class needed = !b->_pinned || b.node == nil ? nil : b->_allowsRotation ? SKPhysicsJointPin.class : SKPhysicsJointFixed.class;
	SKPhysicsBody *to = b.node.parent.physicsBody ?: _ground;
	if (b->_pin && (b->_pin->_a != to || ![b->_pin isKindOfClass:needed])) [self removeJoint:b->_pin];
	if (needed == nil || b->_pin || to->_world != self) return;
	SKPhysicsJoint *pin = [needed jointWithBodyA:to bodyB:b anchor:b->_place];
	pin->_implicit = YES;
	pin->_world = self;
	b->_pin = pin;
	[_joints addObject:pin];
	[self _make:pin];
}

static int depth(SKPhysicsBody *b)
{
	int d = 0;
	for (SKNode *n = b.node; n; n = n->_parent) d++;
	return d;
}

- (void)_step:(double)passed
{
	if (_bodies.count <= 1) return; /* (the ground) */
	NSArray<SKPhysicsBody *> *bodies = [_bodies copy];
	for (SKPhysicsBody *b in bodies) {
		[b _followNode];
		/* (macOS wakes them all in each frame: one that came to rest does so again and again, and
		 * one that is told to rest in the air falls) */
		if (b->_dynamic && b->_body) b->_body->SetAwake(true);
	}
	for (SKPhysicsBody *b in bodies)
		if (b->_pinned || b->_pin) [self _pin:b];
	for (SKFieldNode *f in _fields) [f _place];
	const float step = 1 / 120.0f;
	_behind += (double)MIN((float)passed, 1.0f) * _speed;
	while (_behind >= step) {
		_time += step;
		_b2->Step(step, 8, 3);
		_behind -= step;
	}
	while (_late.count) {
		void (^what)(void) = _late[0];
		[_late removeObjectAtIndex:0];
		what();
	}
	/* A node is placed in its parent, so the parent goes first. */
	bodies = [bodies sortedArrayWithOptions:NSSortStable usingComparator:^NSComparisonResult(SKPhysicsBody *a, SKPhysicsBody *b) {
		int x = depth(a), y = depth(b);
		return x < y ? NSOrderedAscending : x > y ? NSOrderedDescending : NSOrderedSame;
	}];
	for (SKPhysicsBody *b in bodies) [b _moveNode];
	_listener->tell();
	_b2->ClearForces();
}

- (vector_float3)sampleFieldsAt:(vector_float3)p { return simd_make_float3(SKFieldsForce(_fields, UINT32_MAX, p * perMetre, simd_make_float3(0, 0, 0), 1, 1, _time, simd_make_float3(0, 0, 0)).xy, 0); }

/* --- asking what is where --- */

namespace {
struct Query : b2QueryCallback {
	NSMutableArray<SKPhysicsBody *> *found = [NSMutableArray array];
	bool exact = false;
	b2Vec2 at;
	bool ReportFixture(b2Fixture *f) override
	{
		if (exact && !f->TestPoint(at)) return true;
		SKPhysicsBody *b = owner(f);
		if ([found indexOfObjectIdenticalTo:b] == NSNotFound) [found addObject:b];
		return true;
	}
};
struct Hit {
	SKPhysicsBody *body;
	b2Vec2 at, normal;
	float fraction;
};
struct Ray : b2RayCastCallback {
	std::vector<Hit> hits;
	float32 ReportFixture(b2Fixture *f, const b2Vec2 &p, const b2Vec2 &n, float32 fraction) override
	{
		hits.push_back(Hit{ owner(f), p, n, fraction });
		return 1;
	}
};
} // namespace

- (NSArray<SKPhysicsBody *> *)_bodiesIn:(CGRect)r exact:(BOOL)exact
{
	if (CGRectIsEmpty(r) || CGRectIsNull(r)) return @[];
	Query q;
	b2AABB box;
	if (CGRectIsInfinite(r)) box.lowerBound.Set(-1e30f, -1e30f), box.upperBound.Set(1e30f, 1e30f);
	else box.lowerBound = vec(r.origin), box.upperBound = vec(CGPointMake(CGRectGetMaxX(r), CGRectGetMaxY(r)));
	q.exact = exact, q.at = box.lowerBound;
	_b2->QueryAABB(&q, box);
	return q.found;
}

/* (macOS asks half a point down and left of the point) */
static CGRect around(CGPoint p) { return CGRectMake(p.x - 0.5, p.y - 0.5, 1, 1); }

- (SKPhysicsBody *)bodyAtPoint:(CGPoint)p { return [self _bodiesIn:around(p) exact:YES].firstObject; }
- (SKPhysicsBody *)bodyInRect:(CGRect)r { return [self _bodiesIn:r exact:NO].firstObject; }
- (void)enumerateBodiesAtPoint:(CGPoint)p usingBlock:(void (^)(SKPhysicsBody *, BOOL *))block
{
	BOOL stop = NO;
	for (SKPhysicsBody *b in [self _bodiesIn:around(p) exact:YES]) {
		block(b, &stop);
		if (stop) return;
	}
}
- (void)enumerateBodiesInRect:(CGRect)r usingBlock:(void (^)(SKPhysicsBody *, BOOL *))block
{
	BOOL stop = NO;
	for (SKPhysicsBody *b in [self _bodiesIn:r exact:NO]) {
		block(b, &stop);
		if (stop) return;
	}
}

- (void)enumerateBodiesAlongRayStart:(CGPoint)start end:(CGPoint)end usingBlock:(void (^)(SKPhysicsBody *, CGPoint, CGVector, BOOL *))block
{
	b2Vec2 a = vec(start), b = vec(end);
	if (!a.IsValid() || !b.IsValid() || !((b - a).LengthSquared() > 0)) return;
	Ray ray;
	_b2->RayCast(&ray, a, b);
	std::stable_sort(ray.hits.begin(), ray.hits.end(), [](const Hit &x, const Hit &y) { return x.fraction < y.fraction; });
	BOOL stop = NO;
	for (const Hit &h : ray.hits) {
		block(h.body, point(h.at), vector(h.normal), &stop); /* (the normal is in points too, as macOS has it) */
		if (stop) return;
	}
}

- (SKPhysicsBody *)bodyAlongRayStart:(CGPoint)start end:(CGPoint)end
{
	__block SKPhysicsBody *first = nil;
	[self enumerateBodiesAlongRayStart:start end:end usingBlock:^(SKPhysicsBody *b, CGPoint p, CGVector n, BOOL *stop) { first = b, *stop = YES; }];
	return first;
}

/* --- coding --- */

- (void)encodeWithCoder:(NSCoder *)c
{
	[c encodeObject:_bodies forKey:@"_bodies"];
	NSMutableArray *joints = [NSMutableArray array];
	for (SKPhysicsJoint *j in _joints)
		if (!j->_implicit) [joints addObject:j];
	[c encodeObject:joints forKey:@"_joints"];
	[c encodePoint:NSMakePoint(_gravity.dx, _gravity.dy) forKey:@"gravity"];
	[c encodeDouble:_speed forKey:@"speedMultiplier"];
}

- (instancetype)initWithCoder:(NSCoder *)c
{
	if ((self = [super init])) {
		[self _setUp];
		NSPoint g = [c decodePointForKey:@"gravity"];
		_gravity = CGVectorMake(g.x, g.y);
		_speed = (float)[c decodeDoubleForKey:@"speedMultiplier"];
		/* The bodies come with their nodes; the ground is the one that has none, and is made new. */
		[self _makeGround:[SKPhysicsBody bodyWithCircleOfRadius:1]];
		for (SKPhysicsJoint *j in [c decodeObjectOfClasses:[NSSet setWithObjects:NSArray.class, SKPhysicsJoint.class, nil] forKey:@"_joints"]) {
			if (![j isKindOfClass:SKPhysicsJoint.class] || j->_implicit || j->_world) continue;
			[_joints addObject:j];
			j->_world = self;
		}
	}
	return self;
}
@end

@implementation PKPhysicsWorld
@end
