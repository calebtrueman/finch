/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * SpriteKit's actions: where they take a node over time. A renderer steps the
 * scene at times of the test's own, so the numbers are the same each run. To
 * compare Apple's framework and Finch's. No window.
 */
#import <Metal/Metal.h>
#import <SpriteKit/SpriteKit.h>
#include <dlfcn.h>

#define P(format, ...) printf("%s\n", [NSString stringWithFormat:format, ##__VA_ARGS__].UTF8String)

@interface TestScene : SKScene
@property (nonatomic) BOOL talks;
@end
@implementation TestScene
- (void)update:(NSTimeInterval)time { if (_talks) P(@"    update %g", time); }
- (void)didEvaluateActions { if (_talks) printf("    actions\n"); }
- (void)didSimulatePhysics { if (_talks) printf("    physics\n"); }
- (void)didApplyConstraints { if (_talks) printf("    constraints\n"); }
- (void)didFinishUpdate { if (_talks) printf("    finished\n"); }
@end

static double clock_ = 1000;

static BOOL coarse; /* for curves, which are made of a number of lines */

static NSString *state(SKNode *n)
{
	if (coarse) return [NSString stringWithFormat:@"(%.1f, %.1f) r %.1f", n.position.x, n.position.y, n.zRotation];
	NSString *s = [NSString stringWithFormat:@"(%.4f, %.4f) r %.4f s %.4f %.4f a %.4f%s", n.position.x + 0.0, n.position.y + 0.0, n.zRotation + 0.0, n.xScale, n.yScale, n.alpha, n.hidden ? " hidden" : ""];
	if ([n isKindOfClass:SKSpriteNode.class]) {
		SKSpriteNode *p = (id)n;
		NSColor *c = [p.color colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
		s = [s stringByAppendingFormat:@" size %.3f %.3f color %.3f %.3f %.3f %.3f x %.3f", p.size.width, p.size.height, c.redComponent, c.greenComponent, c.blueComponent, c.alphaComponent, p.colorBlendFactor];
	}
	return s;
}

/* Steps a new scene with a node that runs the action, and prints the node. */
static void run(const char *what, SKAction *(^make)(SKNode *node), double step, int steps)
{
	SKRenderer *renderer = [SKRenderer rendererWithDevice:MTLCreateSystemDefaultDevice()];
	TestScene *scene = [TestScene sceneWithSize:CGSizeMake(100, 100)];
	SKSpriteNode *node = [SKSpriteNode spriteNodeWithColor:NSColor.redColor size:CGSizeMake(10, 20)];
	node.position = CGPointMake(10, 20);
	SKNode *child = [SKNode node];
	child.name = @"child";
	[node addChild:child];
	[scene addChild:node];
	renderer.scene = scene;
	[renderer updateAtTime:clock_];
	SKAction *action = make(node);
	P(@"== %s (duration %g)", what, action.duration);
	__block int done = 0;
	[node runAction:action completion:^{ done++; }];
	for (int i = 0; i <= steps; i++) {
		[renderer updateAtTime:clock_ += (i ? step : 0)];
		P(@"  %.3f: %@%@%@", i * step, state(node), done ? @" done" : @"", node.hasActions ? @"" : @" idle");
	}
	if (child.position.x || child.position.y) P(@"  child %@", state(child));
	clock_ += 10;
}

int main(void)
{
	setvbuf(stdout, NULL, _IOLBF, 0);
	@autoreleasepool {
		Dl_info info = { 0 };
		dladdr((__bridge void *)SKAction.class, &info);
		printf("image %s\n", info.dli_fname);
		run("move by", ^(SKNode *n) { return [SKAction moveByX:100 y:-50 duration:1]; }, 0.25, 5);
		run("move to", ^(SKNode *n) { return [SKAction moveTo:CGPointMake(110, 70) duration:1]; }, 0.3, 4);
		run("move to x", ^(SKNode *n) { return [SKAction moveToX:110 duration:1]; }, 0.4, 3);
		run("move to y", ^(SKNode *n) { return [SKAction moveToY:110 duration:1]; }, 0.4, 3);
		run("at once", ^(SKNode *n) { return [SKAction moveTo:CGPointMake(1, 2) duration:0]; }, 0.1, 1);
		for (int mode = 1; mode < 4; mode++)
			run("timing mode", ^(SKNode *n) { SKAction *a = [SKAction moveByX:100 y:0 duration:1]; a.timingMode = mode; return a; }, 0.1, 10);
		run("timing function", ^(SKNode *n) { SKAction *a = [SKAction moveByX:100 y:0 duration:1]; a.timingFunction = ^(float t) { return t * t; }; return a; }, 0.25, 4);
		run("timing mode and function", ^(SKNode *n) { SKAction *a = [SKAction moveByX:100 y:0 duration:1]; a.timingMode = SKActionTimingEaseIn; a.timingFunction = ^(float t) { return 1 - t; }; return a; }, 0.25, 4);
		run("rotate by", ^(SKNode *n) { return [SKAction rotateByAngle:7 duration:1]; }, 0.5, 3);
		run("rotate to", ^(SKNode *n) { n.zRotation = 1; return [SKAction rotateToAngle:-5 duration:1]; }, 0.5, 3);
		run("rotate to, the short way", ^(SKNode *n) { n.zRotation = 1; return [SKAction rotateToAngle:-5 duration:1 shortestUnitArc:YES]; }, 0.5, 3);
		run("rotate to, not the short way", ^(SKNode *n) { n.zRotation = 1; return [SKAction rotateToAngle:-5 duration:1 shortestUnitArc:NO]; }, 0.5, 3);
		run("resize by", ^(SKNode *n) { return [SKAction resizeByWidth:10 height:-5 duration:1]; }, 0.5, 3);
		run("resize to", ^(SKNode *n) { return [SKAction resizeToWidth:50 height:10 duration:1]; }, 0.5, 3);
		run("resize to width", ^(SKNode *n) { return [SKAction resizeToWidth:50 duration:1]; }, 0.5, 3);
		run("resize to height", ^(SKNode *n) { return [SKAction resizeToHeight:50 duration:1]; }, 0.5, 3);
		run("scale by", ^(SKNode *n) { n.xScale = 2; return [SKAction scaleBy:3 duration:1]; }, 0.25, 5);
		run("scale by x and y", ^(SKNode *n) { return [SKAction scaleXBy:3 y:0.5 duration:1]; }, 0.25, 5);
		run("scale to", ^(SKNode *n) { return [SKAction scaleTo:3 duration:1]; }, 0.25, 5);
		run("scale x to", ^(SKNode *n) { return [SKAction scaleXTo:3 duration:1]; }, 0.5, 3);
		run("scale to size", ^(SKNode *n) { return [SKAction scaleToSize:CGSizeMake(30, 30) duration:1]; }, 0.5, 3);
		run("fade out", ^(SKNode *n) { return [SKAction fadeOutWithDuration:1]; }, 0.25, 5);
		run("fade in", ^(SKNode *n) { n.alpha = 0.2; return [SKAction fadeInWithDuration:1]; }, 0.25, 5);
		run("fade by", ^(SKNode *n) { return [SKAction fadeAlphaBy:-0.4 duration:1]; }, 0.5, 3);
		run("fade to", ^(SKNode *n) { return [SKAction fadeAlphaTo:0.3 duration:1]; }, 0.5, 3);
		run("hide", ^(SKNode *n) { return [SKAction hide]; }, 0.5, 1);
		run("unhide", ^(SKNode *n) { n.hidden = YES; return [SKAction unhide]; }, 0.5, 1);
		run("colorize", ^(SKNode *n) { return [SKAction colorizeWithColor:[NSColor colorWithSRGBRed:0 green:1 blue:0.5 alpha:0.5] colorBlendFactor:1 duration:1]; }, 0.5, 3);
		run("blend factor", ^(SKNode *n) { return [SKAction colorizeWithColorBlendFactor:0.5 duration:1]; }, 0.5, 3);
		run("speed by", ^(SKNode *n) { return [SKAction speedBy:2 duration:1]; }, 0.5, 3);
		run("an action with a speed", ^(SKNode *n) { SKAction *a = [SKAction moveByX:100 y:0 duration:1]; a.speed = 2; return a; }, 0.25, 4);
		run("a node with a speed", ^(SKNode *n) { n.speed = 0.5; return [SKAction moveByX:100 y:0 duration:1]; }, 0.5, 4);
		run("sequence", ^(SKNode *n) { return [SKAction sequence:@[ [SKAction moveByX:100 y:0 duration:0.3], [SKAction waitForDuration:0.2], [SKAction moveByX:0 y:100 duration:0.5] ]]; }, 0.2, 6);
		run("a sequence with an instant", ^(SKNode *n) { return [SKAction sequence:@[ [SKAction moveByX:100 y:0 duration:0.3], [SKAction hide], [SKAction scaleTo:2 duration:0], [SKAction moveByX:0 y:100 duration:0.3] ]]; }, 0.2, 4);
		run("a sequence that eases", ^(SKNode *n) { SKAction *a = [SKAction sequence:@[ [SKAction moveByX:100 y:0 duration:0.5], [SKAction moveByX:0 y:100 duration:0.5] ]]; a.timingMode = SKActionTimingEaseIn; return a; }, 0.2, 6);
		run("sequence with speeds", ^(SKNode *n) { SKAction *a = [SKAction moveByX:100 y:0 duration:1]; a.speed = 2; return [SKAction sequence:@[ a, [SKAction moveByX:0 y:100 duration:0.5] ]]; }, 0.2, 7);
		run("group", ^(SKNode *n) { return [SKAction group:@[ [SKAction moveByX:100 y:0 duration:0.5], [SKAction moveByX:0 y:100 duration:1] ]]; }, 0.25, 5);
		run("two moves at once", ^(SKNode *n) { return [SKAction group:@[ [SKAction moveTo:CGPointMake(0, 0) duration:1], [SKAction moveByX:0 y:100 duration:1] ]]; }, 0.25, 5);
		run("repeat", ^(SKNode *n) { return [SKAction repeatAction:[SKAction moveByX:10 y:0 duration:0.3] count:3]; }, 0.2, 6);
		run("repeat a pair", ^(SKNode *n) { return [SKAction repeatAction:[SKAction sequence:@[ [SKAction moveByX:10 y:0 duration:0.3], [SKAction moveByX:0 y:10 duration:0.3] ]] count:2]; }, 0.25, 6);
		run("repeat for ever", ^(SKNode *n) { return [SKAction repeatActionForever:[SKAction rotateByAngle:1 duration:0.3]]; }, 0.2, 6);
		run("a long step", ^(SKNode *n) { return [SKAction repeatActionForever:[SKAction moveByX:10 y:0 duration:0.1]]; }, 1.05, 2);
		run("on a child", ^(SKNode *n) { return [SKAction runAction:[SKAction moveByX:10 y:0 duration:1] onChildWithName:@"child"]; }, 0.5, 3);
		run("removal", ^(SKNode *n) { return [SKAction sequence:@[ [SKAction waitForDuration:0.5], [SKAction removeFromParent], [SKAction moveByX:10 y:0 duration:0.5] ]]; }, 0.4, 3);
		run("custom", ^(SKNode *n) { return [SKAction customActionWithDuration:1 actionBlock:^(SKNode *node, CGFloat t) { P(@"    custom %.4f", t); }]; }, 0.4, 3);
		run("block", ^(SKNode *n) { return [SKAction sequence:@[ [SKAction runBlock:^{ printf("    block\n"); }], [SKAction moveByX:10 y:0 duration:0.5] ]]; }, 0.4, 2);
		CGPathRef path = CGPathCreateWithRect(CGRectMake(0, 0, 100, 50), NULL);
		run("follow", ^(SKNode *n) { return [SKAction followPath:path duration:3]; }, 0.25, 13);
		run("follow from the start", ^(SKNode *n) { return [SKAction followPath:path asOffset:NO orientToPath:NO duration:3]; }, 0.5, 7);
		run("follow at a speed", ^(SKNode *n) { return [SKAction followPath:path speed:100]; }, 0.5, 7);
		CGPathRelease(path);
		CGMutablePathRef curve = CGPathCreateMutable();
		CGPathMoveToPoint(curve, NULL, 5, 5);
		CGPathAddCurveToPoint(curve, NULL, 50, 0, 50, 100, 100, 100);
		CGPathAddQuadCurveToPoint(curve, NULL, 150, 100, 150, 0);
		coarse = YES;
		run("follow a curve", ^(SKNode *n) { return [SKAction followPath:curve asOffset:YES orientToPath:YES duration:2]; }, 0.25, 7); /* (Apple's stops short of the end) */
		coarse = NO;
		CGPathRelease(curve);

		printf("== reversed\n");
		NSDictionary<NSString *, SKAction *> *all = @{
			@"move by" : [SKAction moveByX:10 y:5 duration:1], @"move to" : [SKAction moveTo:CGPointMake(1, 1) duration:1], @"rotate by" : [SKAction rotateByAngle:1 duration:1],
			@"rotate to" : [SKAction rotateToAngle:1 duration:1], @"scale by" : [SKAction scaleBy:4 duration:1], @"scale to" : [SKAction scaleTo:4 duration:1], @"resize by" : [SKAction resizeByWidth:4 height:5 duration:1],
			@"fade in" : [SKAction fadeInWithDuration:1], @"fade out" : [SKAction fadeOutWithDuration:1], @"fade by" : [SKAction fadeAlphaBy:-0.25 duration:1], @"fade to" : [SKAction fadeAlphaTo:0.25 duration:1],
			@"hide" : [SKAction hide], @"unhide" : [SKAction unhide], @"speed by" : [SKAction speedBy:2 duration:1], @"wait" : [SKAction waitForDuration:1],
			@"sequence" : [SKAction sequence:@[ [SKAction moveByX:10 y:0 duration:0.25], [SKAction rotateByAngle:1 duration:0.75] ]],
			@"group" : [SKAction group:@[ [SKAction moveByX:10 y:0 duration:0.25], [SKAction rotateByAngle:1 duration:0.75] ]],
			@"repeat" : [SKAction repeatAction:[SKAction moveByX:10 y:0 duration:0.25] count:2],
		};
		for (NSString *name in [all.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
			SKAction *a = all[name];
			a.timingMode = SKActionTimingEaseIn;
			SKAction *r = [a reversedAction];
			run([name stringByAppendingString:@" back"].UTF8String, ^(SKNode *n) { return r; }, 0.3, 4);
			P(@"  timing %ld speed %g same %d", (long)r.timingMode, r.speed, r == a);
		}

		printf("== keys\n");
		SKRenderer *renderer = [SKRenderer rendererWithDevice:MTLCreateSystemDefaultDevice()];
		TestScene *scene = [TestScene sceneWithSize:CGSizeMake(100, 100)];
		SKNode *n = [SKNode node];
		[scene addChild:n];
		renderer.scene = scene;
		scene.talks = YES;
		[renderer updateAtTime:clock_];
		scene.talks = NO;
		SKAction *a = [SKAction moveByX:10 y:0 duration:1];
		[n runAction:a withKey:@"k"];
		P(@"by key: same %d, other %@, any %d", [n actionForKey:@"k"] == a, [n actionForKey:@"x"], n.hasActions);
		[renderer updateAtTime:clock_ += 0.5];
		P(@"half way %@", state(n));
		[n runAction:[SKAction moveByX:0 y:10 duration:1] withKey:@"k"];
		[renderer updateAtTime:clock_ += 0.5];
		P(@"replaced %@", state(n));
		[n removeActionForKey:@"k"];
		[renderer updateAtTime:clock_ += 0.5];
		P(@"removed %@ any %d", state(n), n.hasActions);
		__block int completions = 0;
		[n runAction:a completion:^{ completions++; }];
		[n removeAllActions];
		[renderer updateAtTime:clock_ += 5];
		P(@"all removed %@, completions %d", state(n), completions);
		[n runAction:a];
		[renderer updateAtTime:clock_ += 0.25];
		n.paused = YES;
		[renderer updateAtTime:clock_ += 0.25];
		P(@"paused %@", state(n));
		[n removeAllActions];
		[scene removeAllChildren];

		printf("== properties\n");
		P(@"wait %g within %d", [SKAction waitForDuration:2].duration, [SKAction waitForDuration:2 withRange:1].duration >= 1.5);
		P(@"forever %g, repeat %g, sequence %g, group %g", [SKAction repeatActionForever:a].duration, [SKAction repeatAction:a count:4].duration, [SKAction sequence:@[ a, a ]].duration, [SKAction group:@[ a, [SKAction waitForDuration:3] ]].duration);
		SKAction *c = [a copy];
		P(@"copy: other %d duration %g mode %ld speed %g; %@", c != a, c.duration, (long)c.timingMode, c.speed, a.className);
		a.duration = 4;
		a.speed = 2;
		P(@"changed: %g %g, the copy %g", a.duration, a.speed, c.duration);
		P(@"empty sequence %g group %g", [SKAction sequence:@[]].duration, [SKAction group:@[]].duration);
	}
	return 0;
}
