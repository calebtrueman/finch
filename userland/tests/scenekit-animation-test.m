/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* SceneKit's animations, stepped by a renderer's clock: key paths, timing, blending, players, events and transactions. The same on macOS and on Finch. */
#include "scenekit-print.h"
#import <objc/runtime.h>
#import <Metal/Metal.h>

static SCNRenderer *renderer;
static double now = 100;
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
	v3("", p.position); v4("", q); v3("", p.scale); printf(" %s%s%s\n", number(p.opacity), p.hidden ? " hidden" : "", n.animationKeys.count ? "" : " done");
}
static SCNNode *fresh(void)
{
	SCNScene *s = [SCNScene scene]; SCNNode *n = [SCNNode node]; [s.rootNode addChildNode:n]; n.position = SCNVector3Make(1, 1, 1); n.orientation = SCNVector4Make(.03426, .10602, .14357, .98336); n.scale = SCNVector3Make(1, 2, 3); n.opacity = .75;
	renderer.scene = s; step(1);
	return n;
}
static void run(const char *name, id a, double by, int steps)
{
	printf("%s:\n", name); SCNNode *n = fresh(); [n addAnimation:a forKey:@"k"];
	for (int i = 0; i <= steps; i++) { step(i ? by : 0); state(n); }
}
/* Frames on the real clock, and then what shows, to what a slow machine may be late. */
static void go(double seconds)
{
	double end = CACurrentMediaTime() + seconds;
	do {
		[SCNTransaction flush];
		[renderer updateAtTime:CACurrentMediaTime()];
		usleep(3000);
	} while (CACurrentMediaTime() < end);
}
static void near(SCNNode *n, double x)
{
	double is = n.presentationNode.position.x;
	if (fabs(is - x) < .6) printf(" ~%g", x);
	else printf(" %g, not %g", is, x);
}
static CABasicAnimation *basic(NSString *path, id from, id to)
{
	CABasicAnimation *a = [CABasicAnimation animationWithKeyPath:path]; a.fromValue = from; a.toValue = to; a.duration = 1;
	return a;
}
static NSValue *V(double x, double y, double z) { return [NSValue valueWithSCNVector3:SCNVector3Make(x, y, z)]; }
static NSValue *W(double x, double y, double z, double w) { return [NSValue valueWithSCNVector4:SCNVector4Make(x, y, z, w)]; }
static NSValue *M(SCNMatrix4 m) { return [NSValue valueWithSCNMatrix4:m]; }
static CABasicAnimation *with(void (^set)(CABasicAnimation *))
{
	CABasicAnimation *a = basic(@"position.x", @0, @8); set(a);
	return a;
}
static void info(const char *name, SCNAnimation *a)
{
	printf("%s: %s %g %s %g %g %d %d %g %d %g %g %d %d %d %d %d %lu %d\n", name, plain(a.description).UTF8String, a.duration, a.keyPath.UTF8String, a.blendInDuration, a.blendOutDuration, a.removedOnCompletion, a.appliedOnCompletion, a.repeatCount,
	       a.autoreverses, a.startDelay, a.timeOffset, a.fillsForward, a.fillsBackward, a.usesSceneTimeBase, a.additive, a.cumulative, (unsigned long)a.animationEvents.count, a.timingFunction != nil);
}
int main(void)
{
	setvbuf(stdout, NULL, _IOLBF, 0); digits = 4;
	renderer = [SCNRenderer rendererWithDevice:MTLCreateSystemDefaultDevice() options:nil];
	section("key paths", ^{
		run("position", basic(@"position", V(0, 0, 0), V(4, 8, 2)), .25, 4); run("x", basic(@"position.x", @0, @4), .25, 4); run("y", basic(@"position.y", @0, @4), .5, 2); run("opacity", basic(@"opacity", @0, @1), .25, 4); run("hidden", basic(@"hidden", @NO, @YES), .25, 4);
		run("scale", basic(@"scale", V(1, 1, 1), V(2, 3, 4)), .5, 2); run("scale.z", basic(@"scale.z", @1, @2), .5, 2); run("euler", basic(@"eulerAngles", V(0, 0, 0), V(1, 2, 3)), .25, 4); run("euler.y", basic(@"eulerAngles.y", @0, @2), .25, 4);
		run("rotation", basic(@"rotation", W(0, 1, 0, 0), W(0, 1, 0, 4)), .25, 4); run("other axes", basic(@"rotation", W(1, 0, 0, 1), W(0, 1, 0, 2)), .25, 4); run("rotation.w", basic(@"rotation.w", @0, @2), .25, 4); run("orientation", basic(@"orientation", W(0, 0, 0, 1), W(0, 1, 0, 0)), .25, 4);
		run("transform", basic(@"transform", M(SCNMatrix4Identity), M(SCNMatrix4Rotate(SCNMatrix4MakeTranslation(4, 0, 2), 2, 0, 1, 0))), .25, 4); run("scaled", basic(@"transform", M(SCNMatrix4MakeScale(2, 2, 2)), M(SCNMatrix4MakeScale(4, 1, 1))), .25, 4);
		run("transform.translation", basic(@"transform.translation", V(0, 0, 0), V(1, 2, 3)), .5, 2); run("transform.translation.x", basic(@"transform.translation.x", @0, @4), .5, 2); run("transform.rotation.y", basic(@"transform.rotation.y", @0, @2), .5, 2); run("transform.scale", basic(@"transform.scale", V(1, 1, 1), V(3, 2, 1)), .5, 2);
		run("nothing", basic(@"nothing.x", @0, @4), .5, 2);
	});
	section("from, to, by", ^{
		run("to", basic(@"position.x", nil, @4), .5, 2); run("from", basic(@"position.x", @4, nil), .5, 2); for (int i = 0; i < 4; i++) run("by", with(^(CABasicAnimation *a) { a.fromValue = i & 1 ? @2 : nil; a.toValue = i & 2 ? @3 : nil; a.byValue = @4; }), .5, 2);
		run("neither", basic(@"position.x", nil, nil), .5, 2); run("vector to", basic(@"position", nil, V(3, 3, 3)), .5, 2);
	});
	section("timing", ^{
		run("no duration", with(^(CABasicAnimation *a) { a.duration = 0; }), .125, 3); run("twice", with(^(CABasicAnimation *a) { a.repeatCount = 2; }), .375, 6); run("half", with(^(CABasicAnimation *a) { a.repeatCount = .5; }), .25, 3); run("for a time", with(^(CABasicAnimation *a) { a.repeatDuration = 1.5; }), .25, 7);
		run("for ever", with(^(CABasicAnimation *a) { a.repeatCount = HUGE_VALF; }), .75, 6); run("back", with(^(CABasicAnimation *a) { a.autoreverses = YES; }), .25, 9); run("back twice", with(^(CABasicAnimation *a) { a.autoreverses = YES; a.repeatCount = 2; }), .5, 9); run("cumulative", with(^(CABasicAnimation *a) { a.cumulative = YES; a.repeatCount = 3; }), .5, 7);
		run("additive", with(^(CABasicAnimation *a) { a.additive = YES; }), .5, 2); run("fast", with(^(CABasicAnimation *a) { a.speed = 2; }), .25, 3); run("slow", with(^(CABasicAnimation *a) { a.speed = .5; }), .5, 5); run("backwards", with(^(CABasicAnimation *a) { a.speed = -1; }), .25, 5); run("offset", with(^(CABasicAnimation *a) { a.timeOffset = .5; }), .25, 5);
		run("late", with(^(CABasicAnimation *a) { a.beginTime = .5; }), .25, 7); run("late, filled", with(^(CABasicAnimation *a) { a.beginTime = .5; a.fillMode = kCAFillModeBoth; a.removedOnCompletion = NO; }), .25, 8);
		run("stays", with(^(CABasicAnimation *a) { a.removedOnCompletion = NO; }), .5, 4); run("forwards", with(^(CABasicAnimation *a) { a.fillMode = kCAFillModeForwards; }), .5, 4); run("forwards, stays", with(^(CABasicAnimation *a) { a.fillMode = kCAFillModeForwards; a.removedOnCompletion = NO; }), .5, 4);
		for (NSString *f in @[ kCAMediaTimingFunctionLinear, kCAMediaTimingFunctionEaseIn, kCAMediaTimingFunctionEaseOut, kCAMediaTimingFunctionEaseInEaseOut, kCAMediaTimingFunctionDefault ]) run(f.UTF8String, with(^(CABasicAnimation *a) { a.timingFunction = [CAMediaTimingFunction functionWithName:f]; }), .25, 4);
		run("faded", with(^(CABasicAnimation *a) { a.fadeInDuration = .5; a.fadeOutDuration = .5; a.repeatCount = 2; }), .125, 17);
	});
	section("key frames", ^{
		CAKeyframeAnimation *(^frames)(NSString *, NSArray *) = ^(NSString *path, NSArray *values) { CAKeyframeAnimation *a = [CAKeyframeAnimation animationWithKeyPath:path]; a.values = values; a.duration = 1; return a; };
		CAKeyframeAnimation *a = frames(@"position.x", @[ @0, @4, @2 ]); run("three", a, .125, 9); a.keyTimes = @[ @0, @.25, @1 ]; run("times", a, .125, 9); a.timingFunctions = @[ [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseIn], [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut] ]; run("eased", a, .125, 9);
		a = frames(@"position.x", @[ @0, @4, @2 ]); a.calculationMode = kCAAnimationDiscrete; run("discrete", a, .125, 9); a.keyTimes = @[ @0, @.25, @.5, @1 ]; run("discrete, times", a, .125, 9); a = frames(@"position.x", @[ @0, @4, @2, @8 ]); a.calculationMode = kCAAnimationCubic; run("cubic", a, .125, 9); a.calculationMode = kCAAnimationPaced; run("paced", a, .125, 9);
		run("vectors", frames(@"position", @[ V(0, 0, 0), V(1, 2, 3), V(4, 4, 4) ]), .25, 4); run("turns", frames(@"orientation", @[ W(0, 0, 0, 1), W(0, 1, 0, 0), W(1, 0, 0, 0) ]), .25, 4); run("one", frames(@"position.x", @[ @4 ]), .5, 2); a = frames(@"position.x", @[ @1, @4 ]); a.additive = YES; run("additive", a, .5, 2); a.additive = NO; a.repeatCount = 2; a.autoreverses = YES; run("back", a, .25, 9);
		run("matrices", frames(@"transform", @[ M(SCNMatrix4Identity), M(SCNMatrix4MakeTranslation(4, 2, 0)), M(SCNMatrix4MakeRotation(2, 0, 0, 1)) ]), .25, 4);
	});
	section("groups", ^{
		CAAnimationGroup *g = [CAAnimationGroup animation]; CABasicAnimation *one = basic(@"position.x", @0, @4), *two = basic(@"position.y", @1, @3); two.duration = 2; g.animations = @[ one, two ]; g.duration = 2; run("two", g, .25, 9); g.duration = .5; run("cut", g, .25, 3); g.duration = 2; one.beginTime = .5; one.fillMode = kCAFillModeBoth; run("late", g, .25, 9);
		g.repeatCount = 2; g.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseIn]; run("again", g, .5, 9); g = [CAAnimationGroup animation]; g.animations = @[ basic(@"position.x", @0, @4) ]; run("no duration", g, .25, 3);
	});
	section("several", ^{
		SCNNode *n = fresh(); [n addAnimation:basic(@"position.x", @0, @4) forKey:@"a"]; [n addAnimation:basic(@"position.x", @4, @8) forKey:@"b"]; [n addAnimation:basic(@"position.y", @0, @4) forKey:nil]; printf("%lu\n", (unsigned long)n.animationKeys.count); step(0); step(.5); state(n);
		[n removeAnimationForKey:@"b"]; step(0); state(n); [n addAnimation:basic(@"position.x", @10, @12) forKey:@"a"]; step(0); step(.25); state(n); printf("%lu\n", (unsigned long)n.animationKeys.count); [n removeAllAnimations]; step(0); state(n);
		CABasicAnimation *more = basic(@"position.x", @2, @4); more.additive = YES; [n addAnimation:basic(@"position.x", @4, @8) forKey:@"a"]; [n addAnimation:more forKey:@"b"]; step(0); step(.5); state(n); n.position = SCNVector3Make(9, 9, 9); step(.25); state(n); step(1); state(n);
		SCNNode *child = [SCNNode node]; child.name = @"child"; [n addChildNode:child]; [n addAnimation:basic(@"/child.position.x", @0, @4) forKey:@"c"]; step(0); step(.5); v3("child", child.presentationNode.position); v3("in the world", child.presentationNode.worldPosition); puts("");
	});
	section("pausing", ^{	/* on the real clock, which a player's pauses are measured with */
		SCNNode *n = fresh(); [n addAnimation:basic(@"position.x", @0, @8) forKey:@"a"]; go(.25); near(n, 2); SCNAnimationPlayer *p = [n animationPlayerForKey:@"a"]; p.paused = YES; go(.2); near(n, 2); p.paused = NO; go(.25); near(n, 4); p.speed = 2; go(.125); near(n, 6); go(.4); near(n, 1); printf(" %lu\n", (unsigned long)n.animationKeys.count);
		[n addAnimation:basic(@"position.x", @0, @8) forKey:@"a"]; go(.25); [n pauseAnimationForKey:@"a"]; go(.2); near(n, 2); [n resumeAnimationForKey:@"a"]; go(.25); near(n, 4); [n setSpeed:.5 forAnimationKey:@"a"]; go(.25); near(n, 5); [n removeAllAnimations]; go(.02); near(n, 1); puts("");
		[n addAnimation:basic(@"position.x", @0, @8) forKey:@"a"]; go(.25); n.paused = YES; go(.2); near(n, 2); n.paused = NO; go(.25); near(n, 4); renderer.scene.paused = YES; go(.2); near(n, 4); renderer.scene.paused = NO; go(.125); near(n, 5); [n removeAllAnimations]; go(.02); puts("");
		SCNAnimation *a = [SCNAnimation animationWithCAAnimation:basic(@"position.x", @0, @8)]; p = [SCNAnimationPlayer animationPlayerWithAnimation:a]; p.blendFactor = .5; [n addAnimationPlayer:p forKey:@"p"]; printf("%d", p.paused); go(.1); near(n, 1); [p play]; printf(" %d", p.paused); go(.25); near(n, 1.5); go(.25); near(n, 2.5);
		[p stop]; go(.02); near(n, 1); printf(" %d %lu", p.paused, (unsigned long)n.animationKeys.count); [p play]; go(.25); near(n, 1.5); p.blendFactor = 1; [p stopWithBlendOutDuration:.5]; printf(" %d", p.paused); go(.25); near(n, 2.5); go(.3); near(n, 1); [p play]; go(.25); near(n, 2); [n removeAllAnimations]; go(.02); puts("");
		[n addAnimation:with(^(CABasicAnimation *b) { b.fromValue = @5; b.toValue = @5; b.repeatCount = 9; }) forKey:@"q"]; go(.1); near(n, 5); [n removeAnimationForKey:@"q" blendOutDuration:.5]; printf(" %lu", (unsigned long)n.animationKeys.count); go(.25); near(n, 3); go(.3); near(n, 1);
		CABasicAnimation *late = with(^(CABasicAnimation *b) { b.beginTime = CACurrentMediaTime() + .3; }); [n addAnimation:late forKey:@"l"]; go(.2); near(n, 1); go(.35); near(n, 2);
	});
	section("what is told", ^{
		SCNNode *n = fresh(); SCNAnimation *a = [SCNAnimation animationWithCAAnimation:basic(@"position.x", @0, @8)]; a.animationDidStart = ^(SCNAnimation *x, id<SCNAnimatable> r) { printf(" started %d %d", x.duration == 1, r == n); }; a.animationDidStop = ^(SCNAnimation *x, id<SCNAnimatable> r, BOOL done) { printf(" stopped %d %d %d", x.duration == 1, r == n, done); };
		SCNAnimationEventBlock told = ^(id<SCNAnimation> x, id node, BOOL back) { printf(" [event %d %d]", node == n, back); }; a.animationEvents = @[ [SCNAnimationEvent animationEventWithKeyTime:.3 block:told], [SCNAnimationEvent animationEventWithKeyTime:.8 block:told] ];
		for (int k = 0; k < 4; k++) { a.repeatCount = k == 1 ? 2 : 0; a.autoreverses = k == 2; [n addAnimation:a forKey:@"a"]; for (int i = 0; i < 10; i++) { step(i ? .25 : 0); if (k == 3 && i == 2) [n removeAnimationForKey:@"a"]; [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.01]]; printf(" %d", i); } puts(""); }
		a = [SCNAnimation animationWithCAAnimation:basic(@"position", V(0, 0, 0), V(8, 8, 8))]; a.appliedOnCompletion = YES; [n addAnimation:a forKey:@"a"]; for (int i = 0; i < 4; i++) { step(i ? .5 : 0); state(n); v3(" itself", n.position); } puts("");
	});
	section("values", ^{
		info("new", [SCNAnimation new]); CABasicAnimation *b = basic(@"position.y", @1, @8); info("basic", [SCNAnimation animationWithCAAnimation:b]); b.duration = 2; b.repeatCount = 3; b.autoreverses = YES; b.beginTime = 1; b.timeOffset = .5; b.fillMode = kCAFillModeBoth; b.additive = YES; b.cumulative = YES; b.removedOnCompletion = NO; b.speed = 2;
		b.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseIn]; b.fadeInDuration = .3; b.fadeOutDuration = .4; b.usesSceneTimeBase = YES; SCNAnimation *a = [SCNAnimation animationWithCAAnimation:b]; info("all", a); showArchive(a); info("read", again(a)); info("copy", [a copy]);
		SCNAnimationPlayer *p = [SCNAnimationPlayer animationPlayerWithAnimation:a]; printf("%s %g %g %d %d\n", plain(p.description).UTF8String, p.speed, p.blendFactor, p.paused, p.animation == a); showArchive(p); p = [p copy]; printf("%g %g %d %d\n", p.speed, p.blendFactor, p.paused, p.animation == a);
		CAAnimation *back = [CAAnimation animationWithSCNAnimation:a]; printf("%s %g %g %d %g %s\n", object_getClassName(back), back.duration, back.repeatCount, back.autoreverses, back.beginTime, [back isKindOfClass:CAPropertyAnimation.class] ? ((CAPropertyAnimation *)back).keyPath.UTF8String : "");
		for (int i = 0; i < 4; i++) { SCNTimingFunction *t = [SCNTimingFunction functionWithTimingMode:(SCNActionTimingMode)i]; printf("%s", plain(t.description).UTF8String); showArchive(t); } showArchive([SCNTimingFunction functionWithCAMediaTimingFunction:[CAMediaTimingFunction functionWithControlPoints:.1 :.2 :.3 :.4]]);
		SCNNode *n = [SCNNode node]; [n addAnimation:b forKey:@"b"]; [n addAnimationPlayer:p forKey:@"p"]; printf("%d %s %d %d %d\n", [n animationPlayerForKey:@"p"] == p, object_getClassName([n animationForKey:@"b"]), [n animationPlayerForKey:@"b"].paused, [n animationPlayerForKey:@"none"] == nil, [n isAnimationForKeyPaused:@"b"]);
		n = [n clone]; printf(" %lu", (unsigned long)n.animationKeys.count);
	});
	section("on other things", ^{
		SCNNode *n = fresh(); SCNBox *b = [SCNBox boxWithWidth:1 height:1 length:1 chamferRadius:0]; n.geometry = b; n.light = [SCNLight light]; n.camera = [SCNCamera camera]; n.morpher = [SCNMorpher new]; n.morpher.targets = @[ [SCNBox boxWithWidth:2 height:1 length:1 chamferRadius:0], [SCNBox boxWithWidth:3 height:1 length:1 chamferRadius:0] ];
		SCNMaterial *m = b.firstMaterial; [m setValue:@1 forKey:@"amount"]; step(0);
		void (^show)(void) = ^{
			SCNNode *p = n.presentationNode; SCNMaterial *q = p.geometry.firstMaterial; printf(" %s %s %s %s", number(p.light.intensity), number(p.camera.fieldOfView), number(p.camera.zFar), number(((SCNBox *)p.geometry).width)); rgb(p.light.color);
			printf(" %s %s %s", number(q.transparency), number(q.diffuse.intensity), number(q.diffuse.contentsTransform.m41)); rgb(q.diffuse.contents); printf(" %s %s %s\n", number([[q valueForKey:@"amount"] doubleValue]), number([p.morpher weightForTargetAtIndex:0]), number([p.morpher weightForTargetAtIndex:1]));
		};
		void (^on)(const char *, id<SCNAnimatable>, CAAnimation *) = ^(const char *name, id<SCNAnimatable> object, CAAnimation *a) { printf("%s:\n", name); [object addAnimation:a forKey:@"k"]; step(0); show(); step(.5); show(); [object removeAllAnimations]; step(.6); show(); };
		on("light", n, basic(@"light.intensity", @0, @100)); on("itself", n.light, basic(@"intensity", @0, @100)); on("its color", n.light, basic(@"color", NSColor.blackColor, NSColor.redColor)); on("to", n.light, basic(@"intensity", nil, @0)); on("camera", n.camera, basic(@"fieldOfView", @10, @20)); on("far", n, basic(@"camera.zFar", @10, @20)); on("box", b, basic(@"width", @2, @4)); on("box on the node", n, basic(@"geometry.width", @2, @4));
		on("material", m, basic(@"transparency", @0, @.5)); on("diffuse", m, basic(@"diffuse.contents", NSColor.redColor, NSColor.blueColor)); on("on the node", n, basic(@"geometry.firstMaterial.diffuse.contents", NSColor.redColor, NSColor.blueColor)); on("by index", n, basic(@"geometry.materials[0].transparency", @0, @.5)); on("on the geometry", b, basic(@"firstMaterial.transparency", @0, @.5)); on("property", m.diffuse, basic(@"contents", NSColor.redColor, NSColor.blueColor));
		on("its intensity", m.diffuse, basic(@"intensity", @0, @.5)); on("its transform", m.diffuse, basic(@"contentsTransform", M(SCNMatrix4Identity), M(SCNMatrix4MakeTranslation(2, 0, 0)))); on("the app's", m, basic(@"amount", @2, @4)); on("weight", n.morpher, basic(@"weights[0]", @0, @1)); on("weight on the node", n, basic(@"morpher.weights[1]", @0, @1)); printf("%s %s %s", number(n.light.intensity), number(b.width), number(m.transparency));
	});
	section("transactions", ^{
		SCNNode *n = fresh(); __block int done = 0; go(.02);
		void (^half)(const char *, void (^)(void), void (^)(void)) = ^(const char *name, void (^set)(void), void (^show)(void)) {
			go(0); [SCNTransaction begin]; [SCNTransaction setAnimationDuration:100]; [SCNTransaction setAnimationTimingFunction:[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear]]; [SCNTransaction setCompletionBlock:^{ done++; }]; set(); [SCNTransaction commit];
			double t = CACurrentMediaTime(); [renderer updateAtTime:t + 50]; printf("%s:", name); show(); [renderer updateAtTime:t + 101]; show(); [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.03]]; printf(" %d\n", done);
		};
		digits = 2; void (^turned)(void) = ^{ m4("", n.presentationNode.transform); };
		half("position", ^{ n.position = SCNVector3Make(5, 5, 5); n.opacity = .25; printf("%g %g %lu ", n.position.x, n.opacity, (unsigned long)n.animationKeys.count); }, ^{ v3("", n.presentationNode.position); printf(" %s", number(n.presentationNode.opacity)); });
		n.eulerAngles = SCNVector3Make(0, 0, 0); half("the long way", ^{ n.eulerAngles = SCNVector3Make(0, 4.5, 0); }, turned); half("two axes", ^{ n.eulerAngles = SCNVector3Make(1, 0, 2); }, turned); n.orientation = SCNVector4Make(0, 0, .6, .8); half("orientation", ^{ n.orientation = SCNVector4Make(.6, 0, 0, .8); }, turned); half("transform", ^{ n.transform = SCNMatrix4Rotate(SCNMatrix4MakeTranslation(2, 0, 0), 2, 0, 1, 0); }, turned);
		half("scale", ^{ n.scale = SCNVector3Make(3, 3, 3); }, ^{ v3("", n.presentationNode.scale); }); half("pivot", ^{ n.pivot = SCNMatrix4MakeTranslation(2, 0, 0); }, ^{ m4("", n.presentationNode.pivot); }); half("hidden", ^{ n.hidden = YES; }, ^{ printf(" %d", n.presentationNode.hidden); }); half("twice", ^{ n.position = SCNVector3Make(9, 9, 9); n.position = SCNVector3Make(6, 6, 6); }, ^{ v3("", n.presentationNode.position); });
		SCNBox *b = [SCNBox boxWithWidth:1 height:1 length:1 chamferRadius:0]; n.geometry = b; n.light = [SCNLight light]; n.camera = [SCNCamera camera]; n.morpher = [SCNMorpher new]; n.morpher.targets = @[ [SCNBox boxWithWidth:2 height:1 length:1 chamferRadius:0] ]; SCNMaterial *m = b.firstMaterial; m.diffuse.contents = NSColor.blackColor;
		half("box", ^{ b.width = 3; b.widthSegmentCount = 5; b.chamferRadius = .4; }, ^{ SCNBox *p = (SCNBox *)n.presentationNode.geometry; printf(" %s %ld %s", number(p.width), (long)p.widthSegmentCount, number(p.chamferRadius)); }); half("weights", ^{ [n.morpher setWeight:1 forTargetAtIndex:0]; }, ^{ printf(" %s", number([n.presentationNode.morpher weightForTargetAtIndex:0])); });
		half("light", ^{ n.light.color = NSColor.blackColor; n.light.zFar = 50; n.light.castsShadow = YES; }, ^{ SCNLight *l = n.presentationNode.light; rgb(l.color); printf(" %s %d", number(l.zFar), l.castsShadow); }); half("camera", ^{ SCNCamera *c = n.camera; c.fieldOfView = 20; c.zFar = 50; c.wantsHDR = YES; c.saturation = 0; }, ^{ SCNCamera *c = n.presentationNode.camera; printf(" %s %s %d %s", number(c.fieldOfView), number(c.zFar), c.wantsHDR, number(c.saturation)); });
		half("material", ^{ m.shininess = .5; m.transparency = 0; m.diffuse.contents = NSColor.whiteColor; m.diffuse.intensity = 0; }, ^{ SCNMaterial *p = n.presentationNode.geometry.firstMaterial; printf(" %s %s %s", number(p.shininess), number(p.transparency), number(p.diffuse.intensity)); rgb(p.diffuse.contents); });
		half("new material", ^{ SCNMaterial *k = [SCNMaterial material]; k.diffuse.contents = NSColor.redColor; k.transparency = .2; b.firstMaterial = k; }, ^{ SCNMaterial *p = n.presentationNode.geometry.firstMaterial; printf(" %s", number(p.transparency)); rgb(p.diffuse.contents); });
		half("new node", ^{ SCNNode *k = [SCNNode node]; k.position = SCNVector3Make(5, 5, 5); k.name = @"k"; [n addChildNode:k]; }, ^{ v3("", [n childNodeWithName:@"k" recursively:NO].presentationNode.position); });
		half("without actions", ^{ [SCNTransaction setDisableActions:YES]; n.position = SCNVector3Make(1, 1, 1); }, ^{ v3("", n.presentationNode.position); }); half("a loose one", ^{ [SCNNode node].position = SCNVector3Make(1, 1, 1); }, ^{});
		[SCNTransaction begin]; printf("%g", SCNTransaction.animationDuration); [SCNTransaction setAnimationDuration:.4]; __block int first = 0, second = 0; [SCNTransaction setCompletionBlock:^{ first++; }]; n.position = SCNVector3Make(9, 9, 9); [SCNTransaction commit]; go(.05); [SCNTransaction begin]; [SCNTransaction setAnimationDuration:0]; n.position = SCNVector3Make(3, 3, 3); [SCNTransaction commit]; go(.02); v3("jumps", n.presentationNode.position);
		[SCNTransaction begin]; [SCNTransaction setCompletionBlock:^{ second++; }]; CABasicAnimation *own = basic(@"position.y", @0, @8); own.duration = .3; [n addAnimation:own forKey:@"k"]; [SCNTransaction commit]; go(.1); [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.02]]; printf(" %d %d", first, second); go(.4); [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.02]]; printf(" %d", second);
	});
	return 0;
}
