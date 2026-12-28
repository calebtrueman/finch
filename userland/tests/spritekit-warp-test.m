/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * SpriteKit's warps, to compare Apple's framework and Finch's: the grids, their archives, what
 * they make of sprites and effect nodes, and the actions between them.
 */
#import <Metal/Metal.h>
#import <SpriteKit/SpriteKit.h>

#define P(format, ...) printf("%s\n", [NSString stringWithFormat:format, ##__VA_ARGS__].UTF8String)
static SKView *view;

static NSString *told(SKWarpGeometry *warp)
{
	SKWarpGeometryGrid *g = (SKWarpGeometryGrid *)warp;
	if (g == nil) return @"none";
	NSMutableString *s = [NSMutableString stringWithFormat:@"%ldx%ld", (long)g.numberOfColumns, (long)g.numberOfRows];
	for (NSInteger i = 0; i < g.vertexCount; i++) {
		vector_float2 a = [g sourcePositionAtIndex:i], b = [g destPositionAtIndex:i];
		[s appendFormat:@" %.2f,%.2f>%.2f,%.2f", a.x + 0.0001, a.y + 0.0001, b.x + 0.0001, b.y + 0.0001];
	}
	return s;
}

static NSString *failure(void (^block)(void))
{
	@try {
		block();
	} @catch (NSException *e) {
		return [NSString stringWithFormat:@"%@: %@", e.name, e.reason];
	}
	return @"fine";
}

/* A texture that tells where it is: red grows to the right, green upwards. */
static SKTexture *places(void)
{
	NSMutableData *d = [NSMutableData dataWithLength:256 * 256 * 4];
	uint8_t *p = d.mutableBytes;
	for (int y = 0; y < 256; y++)
		for (int x = 0; x < 256; x++, p += 4) p[0] = x, p[1] = y, p[2] = 0, p[3] = 255;
	return [SKTexture textureWithData:d size:CGSizeMake(256, 256)];
}

/* The colours at -45, -35 ... 45 of what a node looks like, by rows from the top, in hundredths: next to
 * what macOS showed (-1: nothing there). Two hundredths are allowed: how fine the pixels are is the screen's. */
static void look(NSString *what, SKNode *node, int step, const int (*wanted)[2])
{
	CGImageRef image = [view textureFromNode:node crop:CGRectMake(-100, -100, 200, 200)].CGImage;
	int w = (int)CGImageGetWidth(image), h = (int)CGImageGetHeight(image), off = 0, count = 0;
	CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
	CGContextRef c = CGBitmapContextCreate(NULL, w, h, 8, w * 4, CGImageGetColorSpace(image) ?: space, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
	CGColorSpaceRelease(space);
	CGContextDrawImage(c, CGRectMake(0, 0, w, h), image);
	const uint8_t *d = CGBitmapContextGetData(c);
	double k = w / 200.0;
	for (int y = 45; y >= -45; y -= step)
		for (int x = -45; x <= 45; x += step, wanted++, count++) {
			const uint8_t *p = d + ((int)((100 - y - 0.25) * k) * w + (int)((x + 100.25) * k)) * 4;
			int u = p[3] < 128 ? -1 : (p[0] * 100 + 127) / 255, v = p[3] < 128 ? -1 : (p[1] * 100 + 127) / 255;
			if (abs(u - (*wanted)[0]) <= 2 && abs(v - (*wanted)[1]) <= 2 && (u < 0) == ((*wanted)[0] < 0)) continue;
			P(@"  %@ at %d, %d: %d, %d instead of %d, %d", what, x, y, u, v, (*wanted)[0], (*wanted)[1]);
			off++;
		}
	P(@"%@: %d of %d as measured", what, count - off, count);
	CGContextRelease(c);
}

#define NO_ { -1, -1 }

static void grids(void)
{
	const vector_float2 to[4] = { { 0, 0 }, { 1, 0 }, { 0.25, 1 }, { 0.75, 1 } };
	SKWarpGeometryGrid *g = [SKWarpGeometryGrid gridWithColumns:1 rows:1 sourcePositions:NULL destPositions:to];
	P(@"grid %@", told([SKWarpGeometryGrid grid]));
	P(@"new %@", told([SKWarpGeometryGrid new]));
	P(@"2x1 %@", told([SKWarpGeometryGrid gridWithColumns:2 rows:1]));
	P(@"places %@", told(g));
	P(@"sources %@", told([[SKWarpGeometryGrid grid] gridByReplacingSourcePositions:to]));
	P(@"places replaced %@", told([[SKWarpGeometryGrid grid] gridByReplacingDestPositions:to]));
	P(@"copy %@", told([g copy]));
	P(@"count %ld", (long)[SKWarpGeometryGrid gridWithColumns:3 rows:4].vertexCount);
	P(@"0 columns: %@", failure(^{ [SKWarpGeometryGrid gridWithColumns:0 rows:1]; }));
	P(@"index 4: %@", failure(^{ [g destPositionAtIndex:4]; }));
	P(@"index -1: %@", failure(^{ [g sourcePositionAtIndex:-1]; }));
	NSData *data = [NSKeyedArchiver archivedDataWithRootObject:g requiringSecureCoding:YES error:NULL];
	P(@"archived %@", told([NSKeyedUnarchiver unarchivedObjectOfClass:SKWarpGeometryGrid.class fromData:data error:NULL]));
	NSDictionary *list = [NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:NULL];
	NSMutableArray *keys = [[[list[@"$objects"][1] allKeys] sortedArrayUsingSelector:@selector(compare:)] mutableCopy];
	P(@"keys %@", [keys componentsJoinedByString:@" "]);
}

static void nodes(void)
{
	const vector_float2 narrow[4] = { { 0, 0 }, { 1, 0 }, { 0.25, 1 }, { 0.75, 1 } }, small[4] = { { 0.25, 0.25 }, { 0.75, 0.25 }, { 0.25, 0.75 }, { 0.75, 0.75 } };
	const vector_float2 big[4] = { { -1, -1 }, { 2, 0 }, { 0, 2 }, { 1, 1 } };
	SKWarpGeometryGrid *trapeze = [SKWarpGeometryGrid gridWithColumns:1 rows:1 sourcePositions:NULL destPositions:narrow];
	SKWarpGeometryGrid *smaller = [SKWarpGeometryGrid gridWithColumns:1 rows:1 sourcePositions:NULL destPositions:small];
	SKSpriteNode *s = [SKSpriteNode spriteNodeWithTexture:places()];
	s.size = CGSizeMake(100, 100);
	SKEffectNode *e = [SKEffectNode node];
	P(@"levels %ld %ld, warpable %d %d %d", (long)s.subdivisionLevels, (long)e.subdivisionLevels, [s conformsToProtocol:@protocol(SKWarpable)], [e conformsToProtocol:@protocol(SKWarpable)], [[SKNode node] conformsToProtocol:@protocol(SKWarpable)]);
	s.warpGeometry = smaller;
	P(@"the same object %d", s.warpGeometry == smaller);
	P(@"frame %@", NSStringFromRect(s.frame));
	s.anchorPoint = CGPointZero;
	P(@"from the corner %@", NSStringFromRect(s.frame));
	s.anchorPoint = CGPointMake(0.5, 0.5);
	s.warpGeometry = [SKWarpGeometryGrid gridWithColumns:1 rows:1 sourcePositions:NULL destPositions:big];
	P(@"bigger %@, size %@", NSStringFromRect([s calculateAccumulatedFrame]), NSStringFromSize(s.size));
	s.subdivisionLevels = 3;
	SKSpriteNode *back = [NSKeyedUnarchiver unarchivedObjectOfClass:SKSpriteNode.class fromData:[NSKeyedArchiver archivedDataWithRootObject:s requiringSecureCoding:YES error:NULL] error:NULL];
	P(@"archived %ld %@", (long)back.subdivisionLevels, told(back.warpGeometry));

	static const int flat[16][2] = { { 5, 95 }, { 35, 95 }, { 65, 95 }, { 95, 95 }, { 5, 65 }, { 35, 65 }, { 65, 65 }, { 95, 65 }, { 5, 35 }, { 35, 35 }, { 65, 35 }, { 95, 35 }, { 5, 5 }, { 35, 5 }, { 65, 5 }, { 95, 5 } };
	s.warpGeometry = [SKWarpGeometryGrid grid];
	look(@"no change", s, 30, flat);
	static const int finer[16][2] = { NO_, { 22, 95 }, { 80, 95 }, NO_, NO_, { 28, 65 }, { 73, 65 }, NO_, NO_, { 32, 35 }, { 69, 35 }, NO_, { 4, 5 }, { 35, 5 }, { 66, 5 }, { 97, 5 } };
	s.warpGeometry = trapeze;
	s.subdivisionLevels = 3;
	look(@"trapeze", s, 30, finer);
	const vector_float2 nine[9] = { { 0, 0 }, { 0.5, 0.2 }, { 1, 0 }, { 0, 0.5 }, { 0.6, 0.5 }, { 1, 0.5 }, { 0, 1 }, { 0.5, 0.8 }, { 1, 1 } };
	s.warpGeometry = [SKWarpGeometryGrid gridWithColumns:2 rows:2 sourcePositions:NULL destPositions:nine];
	static const int waist0[16][2] = { { 5, 98 }, NO_, NO_, { 95, 96 }, { 5, 67 }, { 34, 76 }, { 59, 69 }, { 95, 65 }, { 4, 35 }, { 29, 35 }, { 63, 25 }, { 95, 33 }, { 4, 5 }, NO_, NO_, { 95, 3 } };
	static const int waist2[16][2] = { { 5, 98 }, NO_, NO_, { 95, 97 }, { 5, 66 }, { 32, 71 }, { 61, 72 }, { 95, 66 }, { 4, 35 }, { 31, 31 }, { 61, 28 }, { 95, 35 }, { 5, 4 }, NO_, NO_, { 95, 3 } };
	s.subdivisionLevels = 0;
	look(@"2x2, two triangles each", s, 30, waist0);
	s.subdivisionLevels = 2;
	look(@"2x2, finer", s, 30, waist2);
	static const int inner[16][2] = { { 27, 73 }, { 43, 73 }, { 58, 73 }, { 73, 73 }, { 27, 58 }, { 43, 58 }, { 58, 58 }, { 73, 58 }, { 27, 43 }, { 43, 43 }, { 58, 43 }, { 73, 43 }, { 27, 27 }, { 43, 27 }, { 58, 27 }, { 73, 27 } };
	s.warpGeometry = [SKWarpGeometryGrid gridWithColumns:1 rows:1 sourcePositions:small destPositions:NULL];
	look(@"only the middle", s, 30, inner);
	static const int across[16][2] = { { 95, 95 }, { 65, 95 }, { 35, 95 }, { 5, 95 }, { 95, 65 }, { 65, 65 }, { 35, 65 }, { 5, 65 }, { 95, 35 }, { 65, 35 }, { 35, 35 }, { 5, 35 }, { 95, 5 }, { 65, 5 }, { 35, 5 }, { 5, 5 } };
	const vector_float2 turned[4] = { { 1, 0 }, { 0, 0 }, { 1, 1 }, { 0, 1 } }, wide[4] = { { -1, 0 }, { 2, 0 }, { -1, 1 }, { 2, 1 } };
	s.warpGeometry = [SKWarpGeometryGrid gridWithColumns:1 rows:1 sourcePositions:NULL destPositions:turned];
	look(@"the other way round", s, 30, across);
	static const int edges[16][2] = { { 0, 95 }, { 5, 95 }, { 96, 95 }, { 100, 95 }, { 0, 65 }, { 5, 65 }, { 96, 65 }, { 100, 65 }, { 0, 35 }, { 5, 35 }, { 96, 35 }, { 100, 35 }, { 0, 5 }, { 5, 5 }, { 96, 5 }, { 100, 5 } };
	s.warpGeometry = [SKWarpGeometryGrid gridWithColumns:1 rows:1 sourcePositions:wide destPositions:NULL];
	look(@"past the edges", s, 30, edges);
	/* the middle stays the middle, whatever centerRect says */
	static const int middle[16][2] = { NO_, NO_, NO_, NO_, NO_, { 20, 81 }, { 81, 81 }, NO_, NO_, { 20, 20 }, { 81, 20 }, NO_, NO_, NO_, NO_, NO_ };
	s.warpGeometry = smaller;
	s.centerRect = CGRectMake(0.25, 0.25, 0.5, 0.5);
	look(@"with a centre", s, 30, middle);

	s.warpGeometry = nil;
	s.centerRect = CGRectMake(0, 0, 1, 1);
	[e addChild:s];
	e.warpGeometry = trapeze;
	look(@"an effect node", e, 30, finer);
	e.warpGeometry = smaller;
	P(@"its frame %@ %@", NSStringFromRect(e.frame), NSStringFromRect([e calculateAccumulatedFrame]));
	look(@"smaller", e, 30, middle);
	e.shouldEnableEffects = NO;
	look(@"without effects", e, 30, flat);
}

static void actions(void)
{
	id<MTLDevice> device = MTLCreateSystemDefaultDevice();
	SKRenderer *renderer = [SKRenderer rendererWithDevice:device];
	SKScene *scene = [SKScene sceneWithSize:CGSizeMake(100, 100)];
	SKSpriteNode *s = [SKSpriteNode spriteNodeWithColor:NSColor.redColor size:CGSizeMake(40, 20)];
	[scene addChild:s];
	renderer.scene = scene;
	__block double now = 10;
	[renderer updateAtTime:now];
	const vector_float2 a[4] = { { 0, 0 }, { 1, 0 }, { 0.25, 1 }, { 0.75, 1 } }, b[4] = { { -1, -1 }, { 2, 0 }, { 0, 2 }, { 1, 1 } };
	SKWarpGeometryGrid *plain = [SKWarpGeometryGrid grid], *one = [plain gridByReplacingDestPositions:a], *two = [plain gridByReplacingDestPositions:b];
	SKWarpGeometryGrid *four = [SKWarpGeometryGrid gridWithColumns:2 rows:2], *shown = [one gridByReplacingSourcePositions:a];
	void (^run)(NSString *, SKWarpGeometryGrid *, SKAction *) = ^(NSString *what, SKWarpGeometryGrid *from, SKAction *action) {
		s.warpGeometry = from;
		[s removeAllActions];
		[s runAction:action];
		P(@"%@, %g s", what, action.duration);
		[renderer updateAtTime:now];
		for (int i = 0; i < 6; i++) {
			[renderer updateAtTime:now += 0.25];
			P(@"  %@", told(s.warpGeometry));
		}
	};
	run(@"to a warp from none", nil, [SKAction warpTo:one duration:1]);
	run(@"to a warp", plain, [SKAction warpTo:one duration:1]);
	run(@"with other sources", plain, [SKAction warpTo:shown duration:1]);
	run(@"from another kind", four, [SKAction warpTo:one duration:1]);
	run(@"at once", plain, [SKAction warpTo:one duration:0]);
	run(@"two warps", nil, [SKAction animateWithWarps:@[ one, two ] times:@[ @0.5, @1 ]]);
	run(@"two warps from one", plain, [SKAction animateWithWarps:@[ one, two ] times:@[ @0.5, @1 ]]);
	run(@"and back", plain, [SKAction animateWithWarps:@[ one, two ] times:@[ @0.5, @1.25 ] restore:YES]);
	run(@"and back to none", nil, [SKAction animateWithWarps:@[ one, two ] times:@[ @0.5, @1 ] restore:YES]);
	run(@"reversed", plain, [[SKAction animateWithWarps:@[ one, two ] times:@[ @0.5, @1 ]] reversedAction]);
	SKAction *slow = [SKAction warpTo:one duration:1];
	slow.timingMode = SKActionTimingEaseIn;
	run(@"eased", plain, slow);
	NSData *data = [NSKeyedArchiver archivedDataWithRootObject:[SKAction animateWithWarps:@[ one, two ] times:@[ @0.5, @1 ] restore:YES] requiringSecureCoding:YES error:NULL];
	run(@"archived", plain, [NSKeyedUnarchiver unarchivedObjectOfClass:SKAction.class fromData:data error:NULL]);
	P(@"of two kinds: %@", failure(^{ [SKAction animateWithWarps:@[ one, four ] times:@[ @0.5, @1 ]]; }));
	P(@"too many times: %@", failure(^{ [SKAction animateWithWarps:@[ one ] times:@[ @0.5, @1 ]]; }));
	P(@"none: %@", failure(^{ [SKAction animateWithWarps:@[] times:@[]]; }));
	/* nothing to warp */
	SKNode *n = [SKNode node];
	[scene addChild:n];
	[n runAction:[SKAction warpTo:one duration:0.5]];
	for (int i = 0; i < 4; i++) [renderer updateAtTime:now += 0.25];
	P(@"a plain node is left alone, actions %d", n.hasActions);
}

int main(void)
{
	setvbuf(stdout, NULL, _IOLBF, 0);
	@autoreleasepool {
		view = [[SKView alloc] initWithFrame:NSMakeRect(0, 0, 200, 200)];
		grids();
		nodes();
		actions();
	}
	return 0;
}
