/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* SceneKit's actions, stepped by a renderer's clock: what they do to a node, when they end, their reverses and archives. The same on macOS and on Finch. */
#include "scenekit-print.h"
#import <Metal/Metal.h>

static SCNRenderer *renderer;
static double now = 100;
/* What changed before counts from here on. */
static void step(double time)
{
	[SCNTransaction flush];
	now += time;
	[renderer updateAtTime:now];
}
static void state(SCNNode *n)
{
	SCNNode *p = n.presentationNode; SCNQuaternion q = p.orientation;
	if (q.w < -1e-4 || (fabs(q.w) <= 1e-4 && q.x + q.y + q.z < 0)) q = SCNVector4Make(-q.x, -q.y, -q.z, -q.w);	/* the same turn */
	v3("", p.position); v4("", q); v3("", p.scale); printf(" %s%s%s\n", number(p.opacity), p.hidden ? " hidden" : "", n.hasActions ? "" : " done");
}
static SCNNode *fresh(void)
{
	SCNScene *s = [SCNScene scene]; SCNNode *n = [SCNNode node]; [s.rootNode addChildNode:n]; n.position = SCNVector3Make(1, 1, 1); n.eulerAngles = SCNVector3Make(.1, .2, .3); n.scale = SCNVector3Make(1, 2, 3); n.opacity = .75;
	renderer.scene = s; step(1);
	return n;
}
static void run(const char *name, SCNAction *a, double by, int steps)
{
	printf("%s: %g %ld %g\n", name, a.duration, (long)a.timingMode, a.speed); SCNNode *n = fresh(); [n runAction:a];
	for (int i = 0; i <= steps; i++) { step(i ? by : 0); state(n); }
}
int main(void)
{
	setvbuf(stdout, NULL, _IOLBF, 0); digits = 4;
	renderer = [SCNRenderer rendererWithDevice:MTLCreateSystemDefaultDevice() options:nil];
	SCNAction *move = [SCNAction moveByX:4 y:-2 z:1 duration:1];
	NSArray *simple = @[ move, [SCNAction moveBy:SCNVector3Make(1, 0, 0) duration:0], [SCNAction moveTo:SCNVector3Make(4, 5, 6) duration:1], [SCNAction rotateByX:1 y:0 z:0 duration:1], [SCNAction rotateByX:1 y:2 z:3 duration:1],
		[SCNAction rotateToX:1 y:2 z:3 duration:1], [SCNAction rotateToX:0 y:4 z:0 duration:1], [SCNAction rotateToX:0 y:4 z:0 duration:1 shortestUnitArc:YES], [SCNAction rotateByAngle:4 aroundAxis:SCNVector3Make(0, 2, 0) duration:1],
		[SCNAction rotateToAxisAngle:SCNVector4Make(0, 1, 0, 2) duration:1], [SCNAction scaleBy:2 duration:1], [SCNAction scaleTo:3 duration:1], [SCNAction fadeInWithDuration:1], [SCNAction fadeOutWithDuration:1],
		[SCNAction fadeOpacityBy:-.5 duration:1], [SCNAction fadeOpacityTo:.25 duration:1], [SCNAction hide], [SCNAction unhide], [SCNAction waitForDuration:1] ];
	section("each", ^{ int i = 0; for (SCNAction *a in simple) run([NSString stringWithFormat:@"%d", i++].UTF8String, a, .25, 5); });
	section("back", ^{ int i = 0; for (SCNAction *a in simple) run([NSString stringWithFormat:@"%d", i++].UTF8String, a.reversedAction, .5, 2); });
	section("timing", ^{
		for (int mode = 0; mode < 4; mode++) { SCNAction *a = [move copy]; a.timingMode = (SCNActionTimingMode)mode; run("mode", a, .125, 9); run("back", a.reversedAction, .25, 5); }
		SCNAction *a = [move copy]; a.timingFunction = ^(float t) { return t * t; }; run("own", a, .25, 5); a.timingMode = SCNActionTimingModeEaseIn; run("both", a, .25, 5);
		for (NSNumber *speed in @[ @2, @.5, @0 ]) { a = [move copy]; a.speed = speed.doubleValue; run("speed", a, .25, 5); a = [SCNAction sequence:@[ a, move ]]; run("in a sequence", a, .5, 7); a.speed = 2; run("a fast sequence", a, .5, 4); }
	});
	section("several", ^{
		SCNAction *turn = [SCNAction rotateByX:0 y:1 z:0 duration:.5], *all = [SCNAction sequence:@[ move, turn, [SCNAction scaleTo:2 duration:.25] ]]; run("sequence", all, .3, 7); run("back", all.reversedAction, .3, 7);
		all = [SCNAction group:@[ move, turn, [SCNAction hide] ]]; run("group", all, .3, 5); run("back", all.reversedAction, .3, 5);
		run("three times", [SCNAction repeatAction:move count:3], .4, 9); run("twice a sequence", [SCNAction repeatAction:[SCNAction sequence:@[ move, turn ]] count:2], .4, 9); run("for ever", [SCNAction repeatActionForever:turn], .4, 5);
		all = [SCNAction sequence:@[ move, turn ]]; all.timingMode = SCNActionTimingModeEaseInEaseOut; run("an eased sequence", all, .25, 7); run("nothing", [SCNAction sequence:@[]], .25, 1); run("none", [SCNAction group:@[]], .25, 1); run("not once", [SCNAction repeatAction:move count:0], .25, 2);
		run("a jump", [SCNAction sequence:@[ move, turn, [SCNAction fadeOpacityTo:0 duration:1] ]], 1.75, 2);
	});
	section("blocks", ^{
		SCNNode *n = fresh(); __block int ran = 0; SCNAction *custom = [SCNAction customActionWithDuration:1 actionBlock:^(SCNNode *node, CGFloat t) { printf(" [%d %s]", node == n, number(t)); }];
		[n runAction:custom]; for (int i = 0; i < 6; i++) step(i ? .25 : 0); puts("");
		[n runAction:[SCNAction sequence:@[ [SCNAction waitForDuration:.5], [SCNAction runBlock:^(SCNNode *node) { ran += node == n; }], custom ]]]; for (int i = 0; i < 8; i++) { step(i ? .25 : 0); printf(" %d", ran); } puts("");
		__block int ended = 0; [n runAction:move completionHandler:^{ ended++; }]; for (int i = 0; i < 6; i++) { step(i ? .25 : 0); printf(" %d", ended); } puts("");
		[n runAction:[SCNAction removeFromParentNode]]; step(0); printf("%d", n.parentNode == nil); step(.1); printf(" %d", n.parentNode == nil);
	});
	section("keys", ^{
		SCNNode *n = fresh(); printf("%d %lu", n.hasActions, (unsigned long)n.actionKeys.count); [n runAction:move forKey:@"a"]; [n runAction:[SCNAction waitForDuration:9]]; [n runAction:[SCNAction fadeOutWithDuration:2] forKey:@"b"];
		printf(" %d %s %d %g", n.hasActions, [[[n.actionKeys filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length == 1"]] sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@","].UTF8String, [n actionForKey:@"a"] == move, [n actionForKey:@"a"].duration); printf(" %d %lu\n", [n actionForKey:@"c"] == nil, (unsigned long)n.actionKeys.count);
		step(0); step(.25); state(n); [n runAction:[SCNAction moveByX:0 y:8 z:0 duration:1] forKey:@"a"]; step(0); step(.25); state(n); [n removeActionForKey:@"a"]; step(.25); state(n); [n removeAllActions]; step(.25); state(n);
		n.paused = YES; [n runAction:move]; step(0); step(.5); state(n); n.paused = NO; step(.25); state(n); step(.25); state(n); step(2); state(n);
		SCNNode *child = [SCNNode node]; [n addChildNode:child]; [child runAction:move]; step(0); step(.5); state(child); renderer.scene.paused = YES; step(.25); state(child); renderer.scene.paused = NO; step(.25); step(.25); state(child);
	});
	section("archives", ^{
		for (SCNAction *a in [simple arrayByAddingObjectsFromArray:@[ [SCNAction sequence:@[ move, [SCNAction hide] ]], [SCNAction group:@[ move ]], [SCNAction repeatAction:move count:3], [SCNAction repeatActionForever:move], [SCNAction waitForDuration:2 withRange:1], [SCNAction removeFromParentNode] ]]) {
			printf("%s %g", plain(a.description).UTF8String, a.duration); showArchive(a); SCNAction *r = a.reversedAction; printf("back %d %g", r == a, r.duration); showArchive(r);
		}
		SCNAction *a = [move copy]; a.timingMode = SCNActionTimingModeEaseOut; a.speed = 3; a = again(a); printf("%ld %g\n", (long)a.timingMode, a.speed); run("read", again([SCNAction sequence:@[ move, [SCNAction rotateToX:1 y:2 z:3 duration:1 shortestUnitArc:YES], [SCNAction fadeOpacityBy:.1 duration:.5], [SCNAction scaleBy:2 duration:.5] ]]), .5, 7);
	});
	return 0;
}
