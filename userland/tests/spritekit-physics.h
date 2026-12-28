/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* What SpriteKit's physics tests share: scenes that a renderer without a view steps through time. */
#import <Metal/Metal.h>
#import <SpriteKit/SpriteKit.h>
#include <dlfcn.h>
#include <objc/runtime.h>
#include <stdio.h>

static double T = 1000;
static SKRenderer *R;

#define P(...) printf(__VA_ARGS__)
/* Hundredths, or tenths for what goes on for long, and no -0: beyond that, the order in which the
 * sums are done shows. */
static double grain = 100;
static double r2(double v) { return round(v * grain) / grain + 0.0; }
__attribute__((unused)) static double r3(double v) { return round(v * 1000) / 1000 + 0.0; }

static void setUp(void)
{
	setbuf(stdout, NULL);
	Dl_info info;
	if (dladdr((__bridge void *)SKScene.class, &info)) fprintf(stderr, "SpriteKit: %s\n", info.dli_fname);
	R = [SKRenderer rendererWithDevice:MTLCreateSystemDefaultDevice()];
}

static void frame(double passed) { [R updateAtTime:T += passed]; }

static SKScene *newScene(double gravity)
{
	SKScene *s = [SKScene sceneWithSize:CGSizeMake(1000, 1000)];
	s.physicsWorld.gravity = CGVectorMake(0, gravity);
	R.scene = s;
	[R updateAtTime:T];
	return s;
}

static SKNode *put(SKNode *in, SKPhysicsBody *body, double x, double y)
{
	SKNode *n = [SKNode node];
	n.position = CGPointMake(x, y);
	n.physicsBody = body;
	[in addChild:n];
	return n;
}

/* A box without damping. */
static SKPhysicsBody *box(double w, double h)
{
	SKPhysicsBody *b = [SKPhysicsBody bodyWithRectangleOfSize:CGSizeMake(w, h)];
	b.linearDamping = b.angularDamping = 0;
	return b;
}

static void where(const char *what, SKNode *n)
{
	SKPhysicsBody *b = n.physicsBody;
	P("%s at %.2f %.2f turned %.2f v %.2f %.2f w %.2f%s\n", what, r2(n.position.x), r2(n.position.y), r2(n.zRotation), r2(b.velocity.dx), r2(b.velocity.dy), r2(b.angularVelocity), b.resting && grain == 100 ? " rests" : "");
}

/* An object as an archive has it, in lines with sorted keys. */
__attribute__((unused)) static id plain(id o, NSArray *all, int depth)
{
	if ([o isKindOfClass:NSClassFromString(@"__NSCFType")]) {
		int at = [[[[o description] componentsSeparatedByString:@"value = "] lastObject] intValue];
		return depth > 6 ? @"..." : plain(all[(NSUInteger)at], all, depth + 1);
	}
	if ([o isKindOfClass:NSDictionary.class]) {
		if (o[@"$classname"]) return o[@"$classname"];
		NSMutableDictionary *d = [NSMutableDictionary dictionary];
		for (id k in o) d[k] = plain(o[k], all, depth);
		return d;
	}
	if ([o isKindOfClass:NSArray.class]) {
		NSMutableArray *a = [NSMutableArray array];
		for (id v in o) [a addObject:plain(v, all, depth)];
		return a;
	}
	return o;
}

__attribute__((unused)) static NSDictionary *archived(id<NSCoding> object)
{
	NSKeyedArchiver *a = [[NSKeyedArchiver alloc] initRequiringSecureCoding:NO];
	[object encodeWithCoder:a];
	[a finishEncoding];
	NSDictionary *p = [NSPropertyListSerialization propertyListWithData:a.encodedData options:0 format:NULL error:NULL];
	return plain(p[@"$top"], p[@"$objects"], 0);
}

__attribute__((unused)) static id again(id object)
{
	NSData *d = [NSKeyedArchiver archivedDataWithRootObject:object requiringSecureCoding:NO error:NULL];
	NSKeyedUnarchiver *u = [[NSKeyedUnarchiver alloc] initForReadingFromData:d error:NULL];
	u.requiresSecureCoding = NO;
	return [u decodeObjectForKey:NSKeyedArchiveRootObjectKey];
}
