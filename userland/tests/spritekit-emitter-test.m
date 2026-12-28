/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * SpriteKit's keyframe sequences and particles, to compare Apple's framework and
 * Finch's. No window. Apple's keeps the times of particles as floats and lets them
 * be born by the seconds since the Mac started, so after days their ages are off by
 * an eighth of a second. So their looks are compared after advanceSimulationTime: in
 * a scene whose time is small, and frames near the Mac's time only where ages don't matter.
 */
#import <Metal/Metal.h>
#import <SpriteKit/SpriteKit.h>

#define P(format, ...) printf("%s\n", [NSString stringWithFormat:format, ##__VA_ARGS__].UTF8String)
static SKView *view;

static SKTexture *square(int w, int h)
{
	NSMutableData *d = [NSMutableData dataWithLength:(NSUInteger)(w * h * 4)];
	memset(d.mutableBytes, 255, d.length);
	return [SKTexture textureWithData:d size:CGSizeMake(w, h)];
}

/* --- pictures: the spots in one, in points --- */

typedef struct { double x, y, w, h, area, c[4]; } Spot;

static int spots(SKNode *node, CGRect crop, double zoom, Spot *out, int most)
{
	SKTexture *t = [view textureFromNode:node crop:CGRectMake(crop.origin.x * zoom, crop.origin.y * zoom, crop.size.width * zoom, crop.size.height * zoom)];
	CGImageRef image = t.CGImage;
	int w = (int)CGImageGetWidth(image), h = (int)CGImageGetHeight(image), count = 0;
	uint8_t *d = calloc((size_t)(w * h), 4);
	CGColorSpaceRef space = CGImageGetColorSpace(image), own = space ? CGColorSpaceRetain(space) : CGColorSpaceCreateDeviceRGB();
	CGContextRef c = CGBitmapContextCreate(d, (size_t)w, (size_t)h, 8, (size_t)w * 4, own, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
	CGContextSetBlendMode(c, kCGBlendModeCopy);
	CGContextDrawImage(c, CGRectMake(0, 0, w, h), image);
	double scale = w / crop.size.width;
	int *stack = malloc((size_t)(w * h) * sizeof(int));
	char *seen = calloc((size_t)(w * h), 1);
	for (int from = w * h - 1; from >= 0; from--) {
		int start = from / w * w + (w - 1 - from % w);
		if (seen[start] || d[start * 4 + 3] == 0 || count == most) continue;
		int depth = 0, x0 = w, x1 = 0, y0 = h, y1 = 0;
		Spot s = { 0 };
		stack[depth++] = start;
		seen[start] = 1;
		while (depth) {
			int at = stack[--depth], x = at % w, y = at / w;
			s.area++;
			for (int i = 0; i < 4; i++) s.c[i] += d[at * 4 + i];
			x0 = MIN(x0, x), x1 = MAX(x1, x), y0 = MIN(y0, y), y1 = MAX(y1, y);
			for (int e = 0; e < 4; e++) {
				int nx = x + (e == 0) - (e == 1), ny = y + (e == 2) - (e == 3), n = ny * w + nx;
				if (nx < 0 || ny < 0 || nx >= w || ny >= h || seen[n] || d[n * 4 + 3] == 0) continue;
				seen[n] = 1;
				stack[depth++] = n;
			}
		}
		for (int i = 0; i < 4; i++) s.c[i] /= s.area;
		s.area /= scale * scale;
		s.w = (x1 - x0 + 1) / scale, s.h = (y1 - y0 + 1) / scale;
		s.x = (x0 + x1 + 1) / 2.0 / scale + crop.origin.x, s.y = crop.origin.y + crop.size.height - (y0 + y1 + 1) / 2.0 / scale;
		out[count++] = s;
	}
	free(d), free(stack), free(seen);
	CGContextRelease(c);
	CGColorSpaceRelease(own);
	CGImageRelease(image);
	return count;
}

/* --- scenes --- */

static SKRenderer *renderer;
static SKScene *scene;
static SKNode *world;
static double now;

static void stage(double time)
{
	renderer = [SKRenderer rendererWithDevice:MTLCreateSystemDefaultDevice()];
	scene = [SKScene sceneWithSize:CGSizeMake(400, 400)];
	scene.physicsWorld.gravity = CGVectorMake(0, 0);
	world = [SKNode node];
	[scene addChild:world];
	renderer.scene = scene;
	now = time;
	[renderer updateAtTime:now];
}

static void frames(double step, int n)
{
	while (n--) [renderer updateAtTime:now += step];
}

/* A particle to the point; colours to 4 of 255. */
static void show(const char *what, SKEmitterNode *e)
{
	Spot s[64];
	int n = spots(e.parent, CGRectMake(-100, -100, 200, 200), 4, s, 64);
	P(@"%s: %d", what, n);
	for (int i = 0; i < n; i++)
		P(@"  (%.0f, %.0f) %.0f by %.0f, colour %.0f %.0f %.0f %.0f", s[i].x + 1e-6, s[i].y + 1e-6, s[i].w, s[i].h, s[i].c[0] / 4, s[i].c[1] / 4, s[i].c[2] / 4, s[i].c[3] / 4);
}

static SKEmitterNode *emitter(void)
{
	SKEmitterNode *e = [SKEmitterNode node];
	e.particleTexture = square(2, 2);
	e.particleBirthRate = 10;
	e.particleLifetime = 1;
	e.particleSpeed = 100;
	return e;
}

/* One whose time is small, four times as large. */
static SKEmitterNode *exact(void)
{
	SKEmitterNode *e = emitter();
	SKNode *big = [SKNode node];
	stage(16);
	big.xScale = big.yScale = 4;
	[scene addChild:big];
	[big addChild:e];
	frames(0, 1);
	return e;
}

/* --- sequences --- */

static NSString *plain(id v)
{
	if (![v isKindOfClass:NSColor.class]) return v ? [NSString stringWithFormat:@"%.4f", [v doubleValue]] : @"nil";
	NSColor *c = [v colorUsingColorSpace:NSColorSpace.deviceRGBColorSpace];
	return [NSString stringWithFormat:@"%.3f/%.3f/%.3f/%.3f", c.redComponent, c.greenComponent, c.blueComponent, c.alphaComponent];
}

static void sample(NSString *what, SKKeyframeSequence *s)
{
	for (int mode = 1; mode <= 3; mode++)
		for (int repeat = 1; repeat <= 2; repeat++) {
			s.interpolationMode = mode;
			s.repeatMode = repeat;
			NSMutableString *line = [NSMutableString stringWithFormat:@"%@, mode %d, repeat %d:", what, mode, repeat];
			for (double t = -1.3; t < 5; t += 0.37) [line appendFormat:@" %@", plain([s sampleAtTime:t])];
			P(@"%@", line);
		}
}

static void raises(NSString *what, void (^block)(void))
{
	@try {
		block();
		P(@"%@: fine", what);
	} @catch (NSException *e) {
		P(@"%@: %@", what, e.name);
	}
}

static id again(id object, Class class)
{
	NSError *error = nil;
	NSData *data = [NSKeyedArchiver archivedDataWithRootObject:object requiringSecureCoding:YES error:&error];
	id back = [NSKeyedUnarchiver unarchivedObjectOfClass:class fromData:data error:&error];
	if (back == nil) P(@"no object back: %@", error);
	return back;
}

static void sequences(void)
{
	P(@"== sequences");
	SKKeyframeSequence *s = [[SKKeyframeSequence alloc] initWithKeyframeValues:@[ @1, @3, @2, @10 ] times:@[ @0.5, @1, @2, @4 ]];
	P(@"%lu, mode %ld, repeat %ld", (unsigned long)s.count, (long)s.interpolationMode, (long)s.repeatMode);
	sample(@"numbers", s);
	SKKeyframeSequence *copy = [s copy], *back = again(s, SKKeyframeSequence.class);
	P(@"copy: %lu, modes %ld %ld, equal %d", (unsigned long)copy.count, (long)copy.interpolationMode, (long)copy.repeatMode, [copy isEqual:s]);
	P(@"archived: %lu, modes %ld %ld, %@ at %.2f", (unsigned long)back.count, (long)back.interpolationMode, (long)back.repeatMode, [back getKeyframeValueForIndex:2], [back getKeyframeTimeForIndex:2]);
	sample(@"colours", [[SKKeyframeSequence alloc] initWithKeyframeValues:@[ NSColor.redColor, [NSColor colorWithDeviceRed:0 green:0.5 blue:1 alpha:0.5], NSColor.blackColor ] times:@[ @0, @1, @3 ]]);
	sample(@"not in order", [[SKKeyframeSequence alloc] initWithKeyframeValues:@[ @1, @2, @3 ] times:@[ @2, @1, @3 ]]);
	sample(@"one", [[SKKeyframeSequence alloc] initWithKeyframeValues:@[ @7 ] times:@[ @1 ]]);
	s = [[SKKeyframeSequence alloc] initWithCapacity:4];
	P(@"empty: %lu, %@", (unsigned long)s.count, plain([s sampleAtTime:0]));
	[s addKeyframeValue:@5 time:1];
	[s addKeyframeValue:@6 time:0];
	[s addKeyframeValue:@7 time:2];
	[s setKeyframeValue:@8 forIndex:0];
	[s setKeyframeTime:0.25 forIndex:1];
	[s setKeyframeValue:@9 time:3 forIndex:2];
	for (NSUInteger i = 0; i < s.count; i++) P(@"%@ at %.2f", [s getKeyframeValueForIndex:i], [s getKeyframeTimeForIndex:i]);
	raises(@"value past the end", ^{ [s getKeyframeValueForIndex:3]; });
	raises(@"time past the end", ^{ [s getKeyframeTimeForIndex:3]; });
	raises(@"removal past the end", ^{ [s removeKeyframeAtIndex:3]; });
	raises(@"setting past the end", ^{ [s setKeyframeValue:@1 forIndex:7]; });
	raises(@"unequal counts", ^{ (void)[[SKKeyframeSequence alloc] initWithKeyframeValues:@[ @1 ] times:@[]]; });
	[s removeKeyframeAtIndex:0];
	[s removeLastKeyframe];
	P(@"left: %lu, %@", (unsigned long)s.count, plain([s sampleAtTime:0]));
	[s removeLastKeyframe];
	[s removeLastKeyframe];
	P(@"left: %lu", (unsigned long)s.count);
}

/* --- settings --- */

static NSString *const numbers[] = { @"particleBirthRate", @"particleLifetime", @"particleLifetimeRange", @"particleSpeed", @"particleSpeedRange", @"emissionAngle", @"emissionAngleRange", @"xAcceleration",
	@"yAcceleration", @"particleRotation", @"particleRotationRange", @"particleRotationSpeed", @"particleScale", @"particleScaleRange", @"particleScaleSpeed", @"particleAlpha", @"particleAlphaRange",
	@"particleAlphaSpeed", @"particleColorBlendFactor", @"particleColorBlendFactorRange", @"particleColorBlendFactorSpeed", @"particleColorRedRange", @"particleColorGreenRange", @"particleColorBlueRange",
	@"particleColorAlphaRange", @"particleColorRedSpeed", @"particleColorGreenSpeed", @"particleColorBlueSpeed", @"particleColorAlphaSpeed", @"particleZPosition", @"particleZPositionRange", @"particleZPositionSpeed" };
static const int count = sizeof(numbers) / sizeof(numbers[0]);

static void settings(const char *what, SKEmitterNode *e)
{
	NSMutableString *line = [NSMutableString string];
	for (int i = 0; i < count; i++) [line appendFormat:@" %.5g", [[e valueForKey:numbers[i]] doubleValue]];
	P(@"%s:%@", what, line);
	P(@"  colour %@, position %.2f %.2f range %.2f %.2f, size %.2f %.2f, at most %lu, blend %ld, mask %u, texture %d, action %d", plain(e.particleColor), e.particlePosition.x, e.particlePosition.y,
	    e.particlePositionRange.dx, e.particlePositionRange.dy, e.particleSize.width, e.particleSize.height, (unsigned long)e.numParticlesToEmit, (long)e.particleBlendMode, e.fieldBitMask,
	    e.particleTexture != nil, e.particleAction != nil);
	P(@"  sequences %lu %lu %lu %lu", (unsigned long)e.particleColorSequence.count, (unsigned long)e.particleColorBlendFactorSequence.count, (unsigned long)e.particleScaleSequence.count,
	    (unsigned long)e.particleAlphaSequence.count);
}

static void allSettings(void)
{
	P(@"== settings");
	SKEmitterNode *e = [SKEmitterNode node];
	settings("new", e);
	P(@"%@", e.targetNode);
	for (int i = 0; i < count; i++) [e setValue:@(0.125 * (i + 1)) forKey:numbers[i]];
	e.particleColor = [NSColor colorWithDeviceRed:0.25 green:0.5 blue:0.75 alpha:1];
	e.particlePosition = CGPointMake(3, 4);
	e.particlePositionRange = CGVectorMake(5, 6);
	e.particleSize = CGSizeMake(7, 8);
	e.numParticlesToEmit = 9;
	e.particleBlendMode = SKBlendModeAdd;
	e.fieldBitMask = 0xf0000001;
	e.particleTexture = square(2, 2);
	e.particleAction = [SKAction moveByX:1 y:1 duration:1];
	settings("set", e);
	e.particleColorSequence = [[SKKeyframeSequence alloc] initWithKeyframeValues:@[ NSColor.redColor, NSColor.blueColor ] times:@[ @0, @1 ]];
	e.particleColorBlendFactorSequence = [[SKKeyframeSequence alloc] initWithKeyframeValues:@[ @1 ] times:@[ @0 ]];
	e.particleScaleSequence = [[SKKeyframeSequence alloc] initWithKeyframeValues:@[ @1, @2, @3 ] times:@[ @0, @0.5, @1 ]];
	e.particleAlphaSequence = [[SKKeyframeSequence alloc] initWithKeyframeValues:@[ @1, @2, @3, @4 ] times:@[ @0, @0.5, @0.7, @1 ]];
	settings("copied", [e copy]);
	settings("archived", again(e, SKEmitterNode.class));
	e.particleBirthRate = -4;
	P(@"a rate below nothing: %.2f", e.particleBirthRate);
	SKNode *target = [SKNode node];
	e.targetNode = target;
	P(@"target %d", e.targetNode == target);
	e.targetNode = nil;
	P(@"target %d", e.targetNode != nil);
}

/* --- particles by the time --- */

static void particles(void)
{
	P(@"== particles");
	SKEmitterNode *e = exact();
	[e advanceSimulationTime:0.35];
	show("a third of a second", e);
	e = exact();
	e.particlePosition = CGPointMake(10, 20);
	e.emissionAngle = 0;
	[e advanceSimulationTime:0.35];
	show("from elsewhere, to the right", e);
	e = exact();
	[e advanceSimulationTime:3.33];
	show("longer than they live", e);
	e = exact();
	for (int i = 0; i < 35; i++) [e advanceSimulationTime:0.01];
	show("in small steps", e);
	e = exact();
	e.yAcceleration = -300;
	e.xAcceleration = 100;
	[e advanceSimulationTime:0.75];
	show("accelerated", e);
	e = exact();
	e.numParticlesToEmit = 2;
	[e advanceSimulationTime:0.45];
	show("two at most", e);
	[e advanceSimulationTime:0.25];
	show("and later", e);
	[e advanceSimulationTime:1.5];
	show("and at last", e);
	[e resetSimulation];
	[e advanceSimulationTime:0.45];
	P(@"again: %d", !CGRectIsEmpty(e.frame));
	e = exact();
	e.particleScaleSpeed = 5;
	[e advanceSimulationTime:0.75];
	show("growing", e);
	e = exact();
	e.particleScaleSpeed = -5;
	[e advanceSimulationTime:0.85];
	show("shrinking", e);
	e = exact();
	e.particleAlphaSpeed = -2;
	[e advanceSimulationTime:0.85];
	show("fading", e);
	e = exact();
	e.particleSize = CGSizeMake(4, 10);
	e.particleBirthRate = 4;
	e.particleRotation = M_PI_2;
	[e advanceSimulationTime:0.6];
	show("a size, turned", e);
	e = exact();
	e.particleTexture = nil;
	e.particleSize = CGSizeMake(4, 4);
	e.particleColor = [NSColor colorWithDeviceRed:1 green:0.5 blue:0 alpha:0.5];
	[e advanceSimulationTime:0.35];
	show("without a texture", e);
}

static void colours(void)
{
	P(@"== colours");
	SKEmitterNode *e = exact();
	e.particleColor = [NSColor colorWithDeviceRed:1 green:0.5 blue:0 alpha:1];
	e.particleColorBlendFactor = 0.5;
	[e advanceSimulationTime:0.25];
	show("half mixed in", e);
	e = exact();
	e.particleColor = [NSColor colorWithDeviceRed:1 green:0.5 blue:0 alpha:1];
	e.particleColorBlendFactorSpeed = 2;
	e.particleColorBlueSpeed = 1;
	[e advanceSimulationTime:0.75];
	show("mixed in more and more", e);
	e = exact();
	e.particleColor = [NSColor colorWithDeviceRed:0 green:0 blue:1 alpha:0.5];
	e.particleColorBlendFactor = 1;
	e.particleAlpha = 0.5;
	[e advanceSimulationTime:0.15];
	show("half of half", e);
	for (int mixed = 0; mixed < 2; mixed++) {
		e = exact();
		e.particleColorBlendFactor = 1;
		e.particleColorSequence = [[SKKeyframeSequence alloc] initWithKeyframeValues:@[ NSColor.redColor, NSColor.blueColor ] times:@[ @0, @1 ]];
		e.particleScaleSequence = [[SKKeyframeSequence alloc] initWithKeyframeValues:@[ @1, @4 ] times:@[ @0.2, @0.8 ]];
		e.particleAlphaSequence = [[SKKeyframeSequence alloc] initWithKeyframeValues:@[ @1, @0.25 ] times:@[ @0, @0.5 ]];
		if (mixed) e.particleColorBlendFactorSequence = [[SKKeyframeSequence alloc] initWithKeyframeValues:@[ @0, @1 ] times:@[ @0, @0.5 ]];
		[e advanceSimulationTime:0.75];
		show(mixed ? "and the mix" : "by sequences", e);
	}
}

/* The same random numbers make the same particles. */
static void chance(void)
{
	P(@"== chance");
	SKEmitterNode *e = exact();
	e.particlePositionRange = CGVectorMake(150, 150);
	e.particleSpeed = 0;
	srand(5);
	[e advanceSimulationTime:0.55];
	show("places", e);
	e = exact();
	e.emissionAngleRange = 2 * M_PI;
	e.particleSpeedRange = 60;
	srand(5);
	[e advanceSimulationTime:0.75];
	show("ways", e);
	e = exact();
	e.particleColor = NSColor.grayColor;
	e.particleColorBlendFactor = 0.8;
	e.particleColorBlendFactorRange = 0.2;
	e.particleColorRedRange = e.particleColorGreenRange = e.particleColorBlueRange = 1;
	e.particleAlpha = 0.6;
	e.particleAlphaRange = 0.5;
	e.particleScale = 2;
	e.particleScaleRange = 2;
	srand(7);
	[e advanceSimulationTime:0.75];
	show("looks", e);
}

/* --- in a scene --- */

static void whereabouts(const char *what)
{
	Spot s[64];
	int n = spots(world, CGRectMake(-150, -150, 300, 300), 1, s, 64);
	NSMutableString *line = [NSMutableString stringWithFormat:@"%s: %d", what, n];
	for (int i = 0; i < n; i++) [line appendFormat:@" (%.0f, %.0f)", s[i].x, s[i].y];
	P(@"%@", line);
}

static void targets(void)
{
	P(@"== targets");
	for (int way = 0; way < 3; way++) {
		stage(CACurrentMediaTime());
		SKEmitterNode *e = emitter();
		SKNode *target = [SKNode node];
		e.particleSpeed = 0;
		e.particleBirthRate = 64;
		e.particleLifetime = 100;
		[world addChild:target];
		[world addChild:e];
		if (way < 2) e.targetNode = target;
		now = MAX(now, CACurrentMediaTime());
		frames(1 / 16.0, 1);
		for (int i = 1; i <= 4; i++) {
			if (way == 1) target.position = CGPointMake(-20 * i, 0);
			else e.position = CGPointMake(20 * i, 0);
			frames(1 / 16.0, 1);
		}
		whereabouts(way == 0 ? "the emitter moves" : way == 1 ? "the target moves" : "without a target");
		target.position = CGPointMake(0, 40);
		whereabouts("the target is moved");
		target.hidden = YES;
		whereabouts("the target is hidden");
		target.hidden = NO;
		[e removeFromParent];
		whereabouts("the emitter is gone");
	}
}

/* How far a particle at rest gets in 48 frames, to the right and up, against what Apple's does. */
static void field(NSString *what, SKFieldNode *f, double x, double y, void (^change)(SKEmitterNode *, SKFieldNode *))
{
	stage(CACurrentMediaTime());
	SKEmitterNode *e = emitter();
	e.particleSpeed = 0;
	e.particleLifetime = 5;
	e.numParticlesToEmit = 1;
	e.fieldBitMask = 1;
	f.categoryBitMask = 1;
	if (change) change(e, f);
	if (f) [world addChild:f];
	[world addChild:e];
	Spot a = { 0 }, b = { 0 };
	int n = 0;
	for (int i = 0; i < 100 && n == 0; i++) { /* (the Mac's time may have run on) */
		now = MAX(now, CACurrentMediaTime());
		frames(1 / 64.0, 1);
		n = spots(world, CGRectMake(-150, -150, 300, 300), 1, &a, 1);
	}
	frames(1 / 64.0, 48);
	n += spots(world, CGRectMake(-150, -150, 300, 300), 1, &b, 1);
	double far = hypot(x, y) * 0.08 + 2;
	if (n == 2 && fabs(b.x - a.x - x) <= far && fabs(b.y - a.y - y) <= far) P(@"%@: about (%.0f, %.0f)", what, x, y);
	else P(@"%@: %d, (%.1f, %.1f)", what, n, b.x - a.x, b.y - a.y);
}

static void fields(void)
{
	P(@"== fields");
	SKFieldNode *(^linear)(void) = ^{ return [SKFieldNode linearGravityFieldWithVector:(vector_float3){ 1, 0, 0 }]; };
	void (^aside)(SKEmitterNode *, SKFieldNode *) = ^(SKEmitterNode *e, SKFieldNode *f) { f.position = CGPointMake(100, 0); };
	field(@"none, and an acceleration", nil, 0, 0, ^(SKEmitterNode *e, SKFieldNode *f) { e.yAcceleration = 100; });
	field(@"linear", linear(), 42, 0, nil);
	field(@"linear, and an acceleration", linear(), 42, 0, ^(SKEmitterNode *e, SKFieldNode *f) { e.yAcceleration = 100; });
	field(@"linear, 3 strong", linear(), 126.5, 0, ^(SKEmitterNode *e, SKFieldNode *f) { f.strength = 3; });
	field(@"linear, the emitter turned", linear(), 0, 84.5, ^(SKEmitterNode *e, SKFieldNode *f) { e.zRotation = M_PI_2, e.xScale = e.yScale = 2; });
	field(@"another's", linear(), 0, 0, ^(SKEmitterNode *e, SKFieldNode *f) { f.categoryBitMask = 2; });
	field(@"spring", [SKFieldNode springField], 27, 0, aside);
	field(@"electric", [SKFieldNode electricField], -58, 0, aside);
	field(@"vortex", [SKFieldNode vortexField], 3, -42, aside);
	field(@"drag", [SKFieldNode dragField], 0, 60.5, ^(SKEmitterNode *e, SKFieldNode *f) { e.particleSpeed = 100; });
	field(@"velocity", [SKFieldNode velocityFieldWithVector:(vector_float3){ 1, 0, 0 }], 0, 75, ^(SKEmitterNode *e, SKFieldNode *f) { e.particleSpeed = 100; });
}

int main(void)
{
	@autoreleasepool {
		setvbuf(stdout, NULL, _IOLBF, 0);
		view = [[SKView alloc] initWithFrame:NSMakeRect(0, 0, 400, 400)];
		sequences();
		allSettings();
		particles();
		colours();
		chance();
		targets();
		fields();
	}
	return 0;
}
