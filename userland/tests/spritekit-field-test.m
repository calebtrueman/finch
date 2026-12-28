/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* SpriteKit's fields and regions, and the actions on bodies and fields. Runs on Apple's framework
 * and on Finch's; the output is compared. */
#include "spritekit-physics.h"

static const char *const kinds[] = { "drag", "vortex", "radial", "linear", "velocity", "noise", "turbulence", "spring", "electric", "magnetic", "custom" };

static SKFieldNode *field(int kind)
{
	switch (kind) {
	case 0: return [SKFieldNode dragField];
	case 1: return [SKFieldNode vortexField];
	case 2: return [SKFieldNode radialGravityField];
	case 3: return [SKFieldNode linearGravityFieldWithVector:(vector_float3){ 1, 2, .5 }];
	case 4: return [SKFieldNode velocityFieldWithVector:(vector_float3){ 1, 2, 0 }];
	case 5: return [SKFieldNode noiseFieldWithSmoothness:.5 animationSpeed:1];
	case 6: return [SKFieldNode turbulenceFieldWithSmoothness:.5 animationSpeed:1];
	case 7: return [SKFieldNode springField];
	case 8: return [SKFieldNode electricField];
	case 9: return [SKFieldNode magneticField];
	default: return [SKFieldNode customFieldWithEvaluationBlock:^vector_float3(vector_float3 p, vector_float3 v, float m, float c, NSTimeInterval t) {
		return (vector_float3){ p.x + v.y, p.y + 10 * (float)t, 0 } * m * c;
	}];
	}
}

static void fields(void)
{
	for (int k = 0; k < 11; k++) {
		SKFieldNode *f = field(k);
		P("--- %s: %s strength %g falloff %g least %.5f on %d alone %d mask %x direction %g %g %g smooth %g moves %g\n", kinds[k], class_getName(f.class), f.strength, f.falloff, f.minimumRadius, f.enabled, f.exclusive, f.categoryBitMask, f.direction.x, f.direction.y, f.direction.z, f.smoothness, f.animationSpeed);
		for (int m = 0; m < 7; m++) {
			SKScene *s = newScene(0);
			f = field(k);
			[s addChild:f];
			f.position = CGPointMake(150, 75);
			if (m == 1) f.zRotation = .5;
			if (m == 2) f.xScale = 2, f.yScale = 3;
			if (m == 3) f.strength = 2.5, f.falloff = 1.5;
			if (m == 4) f.minimumRadius = 300;
			if (m == 5) f.smoothness = .1;
			if (m == 6) f.direction = (vector_float3){ 3, -1, 0 };
			SKPhysicsBody *b = box(60, 60);
			b.charge = 2;
			SKNode *n = put(s, b, 40, 30);
			b.velocity = CGVectorMake(100, 50);
			frame(1 / 60.), frame(1 / 60.), where(kinds[k], n);
			vector_float3 v = [s.physicsWorld sampleFieldsAt:(vector_float3){ 10, 30, 0 }], u = [s.physicsWorld sampleFieldsAt:(vector_float3){ 400, 200, 0 }];
			P("  there %.2f %.2f %.2f and %.2f %.2f\n", r2(v.x), r2(v.y), r2(v.z), r2(u.x), r2(u.y));
		}
	}
}

static SKScene *S;
static SKPhysicsBody *B;
static void test(const char *what)
{
	B.velocity = CGVectorMake(0, 0);
	frame(1 / 60.);
	vector_float3 v = [S.physicsWorld sampleFieldsAt:(vector_float3){ 0, 0, 0 }];
	P("%s: v %.2f %.2f there %.2f %.2f\n", what, r2(B.velocity.dx), r2(B.velocity.dy), r2(v.x), r2(v.y));
}

static void which(void)
{
	puts("--- which fields");
	S = newScene(-1);
	SKFieldNode *f = field(3), *g = field(3);
	g.direction = (vector_float3){ 10, 0, 0 };
	[S addChild:f], [S addChild:g];
	B = box(60, 60);
	put(S, B, 0, 0);
	test("both");
	g.exclusive = YES, test("one alone");
	g.enabled = NO, test("that one off");
	g.enabled = YES, g.exclusive = NO, g.categoryBitMask = 2, B.fieldBitMask = 1, test("not for this body");
	B.fieldBitMask = UINT32_MAX, g.region = [[SKRegion alloc] initWithRadius:50], test("in its region");
	g.position = CGPointMake(60, 0), test("out of it");
	g.position = CGPointZero, B.affectedByGravity = NO, test("weightless");
	[g removeFromParent], test("removed");
	SKFieldNode *v = field(4);
	[S addChild:v], B.affectedByGravity = YES, test("a velocity");
	[v removeFromParent];
	f.hidden = YES, test("hidden");

	/* a velocity from a picture */
	uint8_t p[8 * 8 * 4];
	for (int i = 0; i < 64; i++) p[i * 4] = (uint8_t)(127 + i % 8 * 8), p[i * 4 + 1] = (uint8_t)(127 + i / 8 * 8), p[i * 4 + 2] = 127, p[i * 4 + 3] = 255;
	SKTexture *t = [SKTexture textureWithData:[NSData dataWithBytes:p length:sizeof(p)] size:CGSizeMake(8, 8)];
	for (int y = -2; y < 3; y++)
		for (int x = -2; x < 3; x++) {
			SKScene *s = newScene(0);
			SKFieldNode *w = [SKFieldNode velocityFieldWithTexture:t];
			if (y == 1) w.xScale = 2, w.strength = .5;
			if (y == 2) w.zRotation = .5;
			[s addChild:w];
			SKNode *n = put(s, box(10, 10), 40, 0);
			n.physicsBody.velocity = CGVectorMake(x * 30, y * 30);
			frame(1 / 120.), frame(1 / 100.), where("picture", n);
		}
}

static void regions(void)
{
	puts("--- regions");
	SKRegion *r = [[SKRegion alloc] initWithRadius:50], *s = [[SKRegion alloc] initWithSize:CGSizeMake(100, 40)];
	CGPathRef path = CGPathCreateWithRect(CGRectMake(0, 0, 45, 45), NULL);
	SKRegion *p = [[SKRegion alloc] initWithPath:path];
	NSDictionary<NSString *, SKRegion *> *all = @{ @"circle" : r, @"rectangle" : s, @"path" : p, @"everything" : SKRegion.infiniteRegion, @"nothing" : [SKRegion.infiniteRegion inverseRegion], @"outside" : [r inverseRegion], @"both" : [r regionByUnionWithRegion:s], @"less" : [r regionByDifferenceFromRegion:s], @"shared" : [r regionByIntersectionWithRegion:s] };
	CGPathRelease(path);
	static const double at[][2] = { { 0, 0 }, { 0, 30 }, { 49, 0 }, { 49, 19 }, { 60, 0 }, { 40, 35 }, { -20, -30 }, { 1e6, 0 } };
	for (NSString *name in [all.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
		/* (Apple's reads a path back as something else) */
		SKRegion *copy = [all[name] copy], *read = [name isEqual:@"path"] ? p : again(all[name]);
		P("%s:", name.UTF8String);
		for (int i = 0; i < 8; i++) {
			CGPoint q = CGPointMake(at[i][0], at[i][1]);
			P(" %d%d%d", [all[name] containsPoint:q], [copy containsPoint:q], [read containsPoint:q]);
		}
		P("\n");
	}
	for (NSString *name in @[ @"circle", @"rectangle", @"path", @"everything", @"outside", @"both" ]) puts(archived(all[name]).description.UTF8String);
}

static void archives(void)
{
	puts("--- archives");
	for (int k = 0; k < 6; k++) {
		SKFieldNode *f = field(k);
		f.region = [[SKRegion alloc] initWithRadius:5];
		f.exclusive = YES, f.categoryBitMask = 9, f.falloff = 3, f.minimumRadius = 15;
		NSDictionary *d = archived(f);
		for (NSString *key in @[ @"_active", @"_animationSpeed", @"_categoryBitMask", @"_direction", @"_exclusive", @"_falloff", @"_minimumRadius", @"_smoothness", @"_strength" ]) P("%s %s, ", key.UTF8String, [d[key] description].UTF8String);
		SKFieldNode *r = again(f);
		P("\nagain %s %g %g %g %d %x %g %g %d\n", class_getName(r.class), r.direction.x, r.direction.y, r.direction.z, r.exclusive, r.categoryBitMask, r.falloff, r.minimumRadius, [r.region containsPoint:CGPointMake(4, 0)]);
	}
}

static void actions(void)
{
	CGVector v = { 3.07, 4.31 };
	CGPoint p = { 5, 6 };
	NSArray *all = @[ [SKAction applyForce:v duration:.1], [SKAction applyForce:v atPoint:p duration:.1], [SKAction applyTorque:.2 duration:.1], [SKAction applyImpulse:v duration:.1], [SKAction applyImpulse:v atPoint:p duration:.1], [SKAction applyAngularImpulse:.2 duration:.1], [SKAction changeChargeTo:3 duration:.1], [SKAction changeChargeBy:3 duration:.1], [SKAction changeMassTo:3 duration:.1], [SKAction changeMassBy:3 duration:.1], [SKAction repeatAction:[SKAction applyImpulse:v duration:.05] count:2], [SKAction applyImpulse:v duration:0] ];
	for (NSUInteger i = 0; i < all.count; i++)
		for (int way = 0; way < 2; way++) {
			P("--- action %lu%s\n", (unsigned long)i, way ? " reversed" : "");
			SKPhysicsBody *b = box(100, 100);
			b.charge = 1;
			SKNode *n = put(newScene(0), b, 20, 30);
			frame(1 / 60.);
			[n runAction:way ? [all[i] reversedAction] : all[i]];
			for (int k = 0; k < 8; k++) frame(1 / 60.), P("%.3f %.3f %.3f mass %.3f charge %.3f\n", r3(b.velocity.dx), r3(b.velocity.dy), r3(b.angularVelocity), r3(b.mass), r3(b.charge));
		}
	NSArray *ofFields = @[ [SKAction strengthTo:3 duration:.1], [SKAction strengthBy:3 duration:.1], [SKAction falloffTo:3 duration:.1], [SKAction falloffBy:3 duration:.1] ];
	for (NSUInteger i = 0; i < ofFields.count; i++)
		for (int way = 0; way < 2; way++) {
			SKAction *a = way ? [ofFields[i] reversedAction] : ofFields[i];
			P("--- field action %lu%s takes %g\n", (unsigned long)i, way ? " reversed" : "", r3(a.duration));
			SKScene *s = newScene(0);
			SKFieldNode *f = field(2);
			f.strength = 2;
			[s addChild:f];
			frame(1 / 60.);
			[f runAction:a];
			for (int k = 0; k < 8; k++) frame(1 / 60.), P("%.3f %.3f\n", r3(f.strength), r3(f.falloff));
		}
	SKNode *n = [SKNode node];
	[newScene(0) addChild:n];
	for (SKAction *a in all) [n runAction:a];
	frame(1 / 60.), frame(1 / 60.);
	puts("without a body: nothing");
}

int main(void)
{
	@autoreleasepool {
		setUp();
		fields();
		which();
		regions();
		archives();
		actions();
	}
	return 0;
}
