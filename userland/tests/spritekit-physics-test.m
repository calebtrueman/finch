/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* SpriteKit's bodies: what they are made of, how they move and meet, and asking what is where.
 * Runs on Apple's framework and on Finch's; the output is compared. */
#include "spritekit-physics.h"

static void body(const char *what, SKPhysicsBody *b)
{
	P("%s: %s, dynamic %d mass %.3f area %.3f density %g friction %g restitution %g\n", what, b.description.UTF8String, b.dynamic, r3(b.mass), r3(b.area), b.density, b.friction, b.restitution);
}

static CGPathRef polygon(int corners, double radius, int way)
{
	CGMutablePathRef p = CGPathCreateMutable();
	for (int i = 0; i < corners; i++) {
		double a = way * 2 * M_PI * i / corners;
		if (i) CGPathAddLineToPoint(p, NULL, radius * cos(a), radius * sin(a));
		else CGPathMoveToPoint(p, NULL, radius, 0);
	}
	CGPathCloseSubpath(p);
	return (CGPathRef)CFAutorelease(p);
}

static CGPathRef dented(void)
{
	static const CGPoint c[] = { { 0, 0 }, { 150, 0 }, { 150, 150 }, { 75, 40 }, { 0, 150 } };
	CGMutablePathRef p = CGPathCreateMutable();
	CGPathAddLines(p, NULL, c, 5);
	CGPathCloseSubpath(p);
	return (CGPathRef)CFAutorelease(p);
}

static void bodies(void)
{
	puts("--- bodies");
	SKPhysicsBody *b = [SKPhysicsBody bodyWithRectangleOfSize:CGSizeMake(100, 100)];
	P("%s precise %d turns %d pinned %d falls %d damping %.2f %.2f charge %g masks %x %x %x %x v %g w %g rests %d joints %lu\n", class_getName(b.class), b.usesPreciseCollisionDetection, b.allowsRotation, b.pinned, b.affectedByGravity, b.linearDamping, b.angularDamping, b.charge, b.categoryBitMask, b.collisionBitMask, b.contactTestBitMask, b.fieldBitMask, b.velocity.dx, b.angularVelocity, b.resting, (unsigned long)b.joints.count);
	body("rectangle", b);
	body("off centre", [SKPhysicsBody bodyWithRectangleOfSize:CGSizeMake(30, 40) center:CGPointMake(5, 5)]);
	body("tiny", [SKPhysicsBody bodyWithRectangleOfSize:CGSizeMake(3, 3)]);
	body("negative", [SKPhysicsBody bodyWithRectangleOfSize:CGSizeMake(-100, 100)]);
	P("none: %d\n", [SKPhysicsBody bodyWithRectangleOfSize:CGSizeZero] == nil);
	body("circle", [SKPhysicsBody bodyWithCircleOfRadius:50]);
	body("circle off centre", [SKPhysicsBody bodyWithCircleOfRadius:30 center:CGPointMake(5, 5)]);
	for (int i = 3; i < 15; i++) body("polygon", [SKPhysicsBody bodyWithPolygonFromPath:polygon(i, 75, 1)]);
	body("clockwise", [SKPhysicsBody bodyWithPolygonFromPath:polygon(6, 75, -1)]);
	body("dented", [SKPhysicsBody bodyWithPolygonFromPath:dented()]);
	CGPathRef e = CGPathCreateWithEllipseInRect(CGRectMake(-75, -75, 150, 150), NULL);
	body("round path", [SKPhysicsBody bodyWithPolygonFromPath:e]);
	CGPathRelease(e);
	P("no path: %d\n", [SKPhysicsBody bodyWithPolygonFromPath:(CGPathRef)CFAutorelease(CGPathCreateMutable())] == nil);
	body("edge", [SKPhysicsBody bodyWithEdgeFromPoint:CGPointZero toPoint:CGPointMake(100, 0)]);
	body("chain", [SKPhysicsBody bodyWithEdgeChainFromPath:dented()]);
	body("loop", [SKPhysicsBody bodyWithEdgeLoopFromPath:dented()]);
	body("loop of a rectangle", [SKPhysicsBody bodyWithEdgeLoopFromRect:CGRectMake(0, 0, 10, 10)]);
	body("several", [SKPhysicsBody bodyWithBodies:@[ [SKPhysicsBody bodyWithCircleOfRadius:30], [SKPhysicsBody bodyWithRectangleOfSize:CGSizeMake(30, 40)] ]]);
	body("of none", [SKPhysicsBody bodyWithBodies:@[]]);
	body("plain", [SKPhysicsBody new]);
	b.mass = 3;
	P("mass 3: density %.3f\n", r3(b.density));
	b.density = 2;
	P("density 2: mass %.3f\n", r3(b.mass));
	b.velocity = CGVectorMake(NAN, 1);
	P("no number: %g %g\n", b.velocity.dx, b.velocity.dy);
	SKNode *n = [SKNode node];
	n.name = @"n";
	n.physicsBody = b;
	SKPhysicsBody *c = [b copy];
	P("copy: node %d equal %d mass %.3f; of a node: %d %d\n", c.node == nil, [c isEqual:b], r3(c.mass), [n copy] != nil && ((SKNode *)[n copy]).physicsBody != nil, ((SKNode *)[n copy]).physicsBody == b);
	SKNode *m = [SKNode node];
	m.physicsBody = b;
	P("two nodes: %d %d, its is the last: %d\n", n.physicsBody == b, m.physicsBody == b, b.node == m);

	/* pictures: what isn't transparent in them */
	struct { const char *name; int w, h; BOOL (^in)(int x, int y); } pictures[] = {
		{ "all", 64, 64, ^(int x, int y) { return YES; } },
		{ "corner", 64, 64, ^(int x, int y) { return (BOOL)(x < 32 && y < 16); } },
		{ "disc", 64, 64, ^(int x, int y) { return (BOOL)(hypot(x - 31.5, y - 31.5) < 20); } },
		{ "oblong", 64, 32, ^(int x, int y) { return (BOOL)(hypot((x - 31.5) / 2, y - 15.5) < 12); } },
		{ "two", 64, 64, ^(int x, int y) { return (BOOL)((x > 44 && y < 20) || (x < 40 && y > 30)); } },
		{ "bent", 64, 64, ^(int x, int y) { return (BOOL)(x < 20 || y < 20); } },
		{ "nothing", 16, 16, ^(int x, int y) { return NO; } },
		{ "a dot", 16, 16, ^(int x, int y) { return (BOOL)(x == 5 && y == 5); } },
	};
	for (size_t i = 0; i < sizeof(pictures) / sizeof(*pictures); i++) {
		int w = pictures[i].w, h = pictures[i].h;
		NSMutableData *d = [NSMutableData dataWithLength:(NSUInteger)(w * h * 4)];
		for (int y = 0; y < h; y++)
			for (int x = 0; x < w; x++)
				if (pictures[i].in(x, y)) memset((uint8_t *)d.mutableBytes + (y * w + x) * 4, 255, 4);
		SKPhysicsBody *q = [SKPhysicsBody bodyWithTexture:[SKTexture textureWithData:d size:CGSizeMake(w, h)] size:CGSizeMake(150, 150)];
		P("picture of %s: %s area %.1f\n", pictures[i].name, q == nil ? "nothing" : q.description.UTF8String, q.area);
	}
}

static void moving(void)
{
	puts("--- moving");
	double steps[] = { 1 / 60., 1 / 30., 0.1, 0.013, 1 };
	for (int i = 0; i < 5; i++) {
		SKNode *n = put(newScene(-9.8), box(100, 100), 0, 0);
		P("frames of %.3f\n", steps[i]);
		for (int k = 0; k < (i == 4 ? 2 : 4); k++) frame(steps[i]), where("falls", n);
	}
	SKNode *n = put(newScene(-9.8), [SKPhysicsBody bodyWithRectangleOfSize:CGSizeMake(100, 100)], 0, 0);
	for (int k = 0; k < 3; k++) frame(1 / 60.), where("damped", n);
	SKPhysicsBody *b = box(100, 100);
	n = put(newScene(0), b, 0, 0);
	b.velocity = CGVectorMake(60, 0), b.angularVelocity = 1;
	frame(0), frame(1 / 60.), where("speed", n);
	[b applyImpulse:CGVectorMake(10, 20)], where("impulse", n), frame(1 / 60.);
	[b applyAngularImpulse:.1], where("angular", n), frame(1 / 60.);
	[b applyForce:CGVectorMake(1000, 0)], where("force", n), frame(1 / 60.), where("after", n);
	[b applyTorque:1], frame(1 / 60.), where("torque", n);
	[b applyImpulse:CGVectorMake(0, 10) atPoint:CGPointMake(n.position.x + 50, n.position.y)], where("at a point", n);
	[n removeFromParent], where("out", n);
	b.velocity = CGVectorMake(5, 6), where("out", n);

	SKScene *s = newScene(-9.8);
	n = put(s, box(20, 20), 0, 0);
	s.physicsWorld.speed = .5, frame(1 / 60.), where("half speed", n);
	s.physicsWorld.speed = 0, frame(1 / 60.), where("no speed", n);
	s.physicsWorld.speed = 1, n.speed = 0, n.paused = YES, frame(1 / 60.), where("only the node stopped", n);
	s.speed = .5, frame(1 / 60.), where("scene at half speed", n);
	s.paused = YES, frame(1 / 60.), where("scene paused", n);

	/* asleep on the ground, and moved from there */
	s = newScene(-9.8);
	put(s, [SKPhysicsBody bodyWithEdgeFromPoint:CGPointMake(-500, 0) toPoint:CGPointMake(500, 0)], 0, 0);
	n = put(s, box(20, 20), 0, 40);
	int frames = 0;
	while (!n.physicsBody.resting && frames < 200) frame(1 / 60.), frames++;
	P("%d frames, ", frames), where("lies", n);
	n.position = CGPointMake(0, 100);
	for (int i = 0; i < 2; i++) frame(1 / 60.), where("lifted", n);

	/* in a node that is turned and larger */
	s = newScene(0);
	SKNode *in = put(s, nil, 100, 50);
	in.zRotation = M_PI / 2;
	[in setScale:2];
	b = box(20, 20);
	n = put(in, b, 10, 20);
	b.velocity = CGVectorMake(60, 0), b.angularVelocity = 1;
	for (int i = 0; i < 3; i++) frame(1 / 60.), where("nested", n);
	P("mass %.3f\n", r3(b.mass));
	n.xScale = 3, frame(1 / 60.);
	P("mass %.3f\n", r3(b.mass));
}

@interface Contacts : NSObject <SKPhysicsContactDelegate>
@end
@implementation Contacts
- (void)tell:(SKPhysicsContact *)c what:(const char *)what { P("  %s %s and %s at %.2f %.2f normal %.2f %.2f impulse %.1f\n", what, c.bodyA.node.name.UTF8String, c.bodyB.node.name.UTF8String, r2(c.contactPoint.x), r2(c.contactPoint.y), r2(c.contactNormal.dx), r2(c.contactNormal.dy), c.collisionImpulse); }
- (void)didBeginContact:(SKPhysicsContact *)c { [self tell:c what:"begin"]; }
- (void)didEndContact:(SKPhysicsContact *)c { [self tell:c what:"end"]; }
@end

@interface Once : NSObject <SKPhysicsContactDelegate>
@end
@implementation Once
- (void)didBeginContact:(SKPhysicsContact *)c
{
	SKNode *fast = [c.bodyA.node.name isEqual:@"fast"] ? c.bodyA.node : c.bodyB.node;
	P("  %s and %s met\n", c.bodyA.node.name.UTF8String, c.bodyB.node.name.UTF8String);
	[fast removeFromParent];
}
@end

static void meeting(void)
{
	Contacts *contacts = [Contacts new];
	puts("--- meeting");
	for (int m = 0; m < 6; m++) {
		SKScene *s = newScene(0);
		s.physicsWorld.contactDelegate = contacts;
		SKPhysicsBody *a = box(100, 100), *b = box(100, 100);
		SKNode *x = put(s, a, 0, 0), *y = put(s, b, 110, 0);
		x.name = @"a", y.name = @"b";
		a.categoryBitMask = 1, b.categoryBitMask = 2;
		a.collisionBitMask = m == 1 || m == 3 || m == 5 ? 2 : 0, b.collisionBitMask = m == 2 || m == 3 || m == 5 ? 1 : 0;
		if (m >= 3) a.contactTestBitMask = 2;
		a.velocity = CGVectorMake(300, 0);
		P("masks %d\n", m);
		for (int i = 0; i < 6; i++) frame(1 / 60.);
		where("a", x), where("b", y);
		P("touching %lu\n", (unsigned long)a.allContactedBodies.count);
	}
	SKScene *s = newScene(-9.8);
	s.physicsWorld.contactDelegate = contacts;
	put(s, [SKPhysicsBody bodyWithEdgeLoopFromRect:CGRectMake(-200, 0, 400, 400)], 0, 0).name = @"ground";
	SKPhysicsBody *b = [SKPhysicsBody bodyWithCircleOfRadius:20];
	b.contactTestBitMask = UINT32_MAX, b.restitution = .7;
	SKNode *n = put(s, b, 0, 100);
	n.name = @"ball";
	b.velocity = CGVectorMake(50, 0);
	for (int i = 0; i < 120; i++) {
		frame(1 / 60.);
		if (i % 8 == 0) where("ball", n);
	}
	/* gone as soon as they meet */
	Once *once = [Once new];
	s = newScene(0);
	s.physicsWorld.contactDelegate = once;
	SKNode *still = put(s, box(100, 100), 0, 0), *fast = put(s, box(20, 20), 100, 0);
	still.name = @"still", fast.name = @"fast";
	fast.physicsBody.contactTestBitMask = 1;
	fast.physicsBody.velocity = CGVectorMake(-600, 0);
	for (int i = 0; i < 6; i++) frame(1 / 60.);
	P("fast is %s\n", fast.parent ? "there" : "gone");
	where("still", still);
	/* boxes on each other */
	s = newScene(-9.8);
	SKPhysicsBody *floor = [SKPhysicsBody bodyWithRectangleOfSize:CGSizeMake(400, 20) center:CGPointMake(0, -10)];
	floor.dynamic = NO;
	put(s, floor, 0, 0);
	SKNode *low = put(s, [SKPhysicsBody bodyWithRectangleOfSize:CGSizeMake(40, 30)], 0, 18), *high = put(s, [SKPhysicsBody bodyWithRectangleOfSize:CGSizeMake(40, 30)], 9, 49);
	low.zRotation = .1;
	for (int i = 0; i < 60; i++) {
		frame(1 / 60.);
		if (i % 4 == 0 && i < 40) where("low", low), where("high", high);
	}
}

static const char *named(SKPhysicsBody *b) { return b == nil ? "nothing" : b.node.name.UTF8String ?: "unnamed"; }

static void asking(void)
{
	puts("--- asking");
	SKScene *s = newScene(0);
	SKPhysicsWorld *w = s.physicsWorld;
	for (int i = 0; i < 4; i++) put(s, i % 2 ? [SKPhysicsBody bodyWithCircleOfRadius:30] : box(50, 50), i * 100, 500).name = [NSString stringWithFormat:@"n%d", i];
	frame(1 / 60.);
	double at[][2] = { { 0, 500 }, { 100, 529 }, { 122, 522 }, { 25.1, 500 }, { 25.7, 500 }, { 130.3, 500 }, { 133, 500 }, { 50, 500 } };
	for (int i = 0; i < 8; i++) P("at %g %g: %s\n", at[i][0], at[i][1], named([w bodyAtPoint:CGPointMake(at[i][0], at[i][1])]));
	NSMutableArray *found = [NSMutableArray array];
	[w enumerateBodiesInRect:CGRectMake(-10, 490, 220, 20) usingBlock:^(SKPhysicsBody *b, BOOL *stop) { [found addObject:@(named(b))]; }];
	P("in a rectangle: %s; %s\n", [[found sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@" "].UTF8String, named([w bodyInRect:CGRectMake(190, 500, 5, 5)]));
	[w enumerateBodiesAlongRayStart:CGPointMake(-100, 510) end:CGPointMake(400, 510) usingBlock:^(SKPhysicsBody *b, CGPoint p, CGVector n, BOOL *stop) {
		P("ray: %s at %.2f %.2f normal %.2f %.2f\n", named(b), r2(p.x), r2(p.y), r2(n.dx), r2(n.dy));
		if (b.node.position.x > 150) *stop = YES;
	}];
	P("first %s, from there %s, past %s, from inside %s\n", named([w bodyAlongRayStart:CGPointMake(-100, 500) end:CGPointMake(400, 500)]), named([w bodyAlongRayStart:CGPointMake(400, 500) end:CGPointMake(-100, 500)]), named([w bodyAlongRayStart:CGPointMake(0, 590) end:CGPointMake(40, 590)]), named([w bodyAlongRayStart:CGPointMake(0, 500) end:CGPointMake(300, 500)]));
	SKNode *n = put(s, box(10, 10), 0, 700);
	n.name = @"new";
	P("before a step: %s\n", named([w bodyAtPoint:CGPointMake(0, 700)]));
	n.position = CGPointMake(0, 800);
	P("moved: %s %s\n", named([w bodyAtPoint:CGPointMake(0, 700)]), named([w bodyAtPoint:CGPointMake(0, 800)]));
	[n removeFromParent];
	P("gone: %s\n", named([w bodyAtPoint:CGPointMake(0, 700)]));
}

static void archives(void)
{
	puts("--- archives");
	SKPhysicsBody *a = [SKPhysicsBody bodyWithCircleOfRadius:30 center:CGPointMake(1, 2)], *b = [SKPhysicsBody bodyWithRectangleOfSize:CGSizeMake(30, 40) center:CGPointMake(1, 2)];
	a.velocity = CGVectorMake(3, 4), a.charge = 2, a.pinned = YES, a.dynamic = NO, a.contactTestBitMask = 5;
	CGPathRef p = CGPathCreateWithRect(CGRectMake(0, 0, 100, 200), NULL);
	NSArray *all = @[ a, b, [SKPhysicsBody bodyWithEdgeFromPoint:CGPointMake(1, 2) toPoint:CGPointMake(3, 4)], [SKPhysicsBody bodyWithEdgeLoopFromPath:p], [SKPhysicsBody bodyWithEdgeChainFromPath:p], [SKPhysicsBody bodyWithBodies:@[ b, [SKPhysicsBody bodyWithRectangleOfSize:CGSizeMake(60, 20)] ]] ];
	CGPathRelease(p);
	for (SKPhysicsBody *o in all) {
		puts(archived(o).description.UTF8String);
		SKPhysicsBody *r = again(o);

		body("again", r);
		P("%g %g charge %g pinned %d dynamic %d tells %x\n", r.velocity.dx, r.velocity.dy, r.charge, r.pinned, r.dynamic, r.contactTestBitMask);
	}
	/* a whole scene */
	SKScene *s = newScene(-3);
	s.physicsWorld.speed = 2;
	SKNode *x = put(s, box(40, 40), 0, 0), *y = put(s, box(40, 40), 100, 0);
	x.physicsBody.dynamic = NO;
	x.name = @"x", y.name = @"y";
	y.physicsBody.velocity = CGVectorMake(-90, 0);
	s = again(s);
	P("gravity %g speed %g\n", s.physicsWorld.gravity.dy, s.physicsWorld.speed);
	R.scene = s;
	y = [s childNodeWithName:@"y"];
	/* (on macOS a scene from an archive begins with a second at once) */
	s.physicsWorld.speed = 0, frame(1 / 60.), s.physicsWorld.speed = 2;
	for (int i = 0; i < 3; i++) frame(1 / 60.), where("y", y);
}

/* What hangs on how the steps are solved: piles, thin walls, and coming to rest. */
static void solving(void)
{
	for (int k = 0; k < 4; k++) {
		SKScene *s = newScene(-9.8);
		SKNode *b[4];
		int n = k == 0 ? 1 : k == 1 ? 2 : 4;
		put(s, [SKPhysicsBody bodyWithEdgeFromPoint:CGPointMake(-300, 0) toPoint:CGPointMake(300, 0)], 0, 0);
		for (int i = 0; i < n; i++) {
			b[i] = put(s, box(40, 30), i * (k == 1 ? 14 : 9), 20 + i * 32);
			b[i].zRotation = k < 2 ? .1 * (i + 1) : 0;
			if (k == 3) b[i].physicsBody.friction = 0;
		}
		P("pile %d\n", k);
		grain = k == 3 ? 10 : 100; /* (without friction it flies apart, and the last bits come to matter) */
		for (int i = 0; i < (k == 3 ? 100 : 240); i++) {
			frame(1 / 120.);
			if (i % 20 == 19)
				for (int j = 0; j < n; j++) where("box", b[j]);
		}
	}
	grain = 100;
	for (int k = 0; k < 6; k++) {
		SKScene *s = newScene(0);
		SKPhysicsBody *wall = k < 2 ? [SKPhysicsBody bodyWithEdgeFromPoint:CGPointMake(0, -200) toPoint:CGPointMake(0, 200)] : box(4, 400);
		if (k < 4) wall.dynamic = NO;
		else wall.density = 1000;
		put(s, wall, 0, 0);
		SKPhysicsBody *p = [SKPhysicsBody bodyWithCircleOfRadius:5];
		p.linearDamping = 0, p.usesPreciseCollisionDetection = k % 2;
		SKNode *n = put(s, p, -101, 3);
		p.velocity = CGVectorMake(12000, 0);
		for (int i = 0; i < 3; i++) frame(1 / 120.), where("fast", n);
	}
	SKScene *s = newScene(-9.8);
	SKNode *n = put(s, box(40, 30), 0, 300);
	n.physicsBody.resting = YES;
	for (int i = 0; i < 3; i++) frame(1 / 60.), where("told to rest", n);
	put(s, [SKPhysicsBody bodyWithEdgeFromPoint:CGPointMake(-300, 250) toPoint:CGPointMake(300, 250)], 0, 0);
	for (int i = 0; i < 200; i++) {
		frame(1 / 60.);
		if (n.physicsBody.resting) P("rests in frame %d\n", i);
	}
}

int main(void)
{
	@autoreleasepool {
		setUp();
		bodies();
		moving();
		meeting();
		solving();
		asking();
		archives();
	}
	return 0;
}
