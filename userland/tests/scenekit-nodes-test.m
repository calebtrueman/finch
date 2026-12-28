/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* SceneKit's scene graph: transforms, the hierarchy, bounds, transactions, archives. The same on macOS and on Finch. */
#include "scenekit-print.h"

static SCNNode *named(NSString *name)
{
	SCNNode *n = [SCNNode node];
	n.name = name;
	return n;
}
static void children(SCNNode *n) { printf(" %s:%s", n.name.UTF8String, [[n.childNodes valueForKey:@"name"] componentsJoinedByString:@","].UTF8String); }
static void parts(const char *title, SCNNode *n)
{
	printf("%s", title);
	v3("p", n.position); v4("r", n.rotation); v4("q", n.orientation); v3("e", n.eulerAngles); v3("s", n.scale);
	printf("\n ");
	m4("t", n.transform);
	puts("");
}
static void box(SCNNode *n)
{
	SCNVector3 lo = { 9, 9, 9 }, hi = { 9, 9, 9 }, c = { 9, 9, 9 };
	CGFloat r = 9;
	printf(" box %d", [n getBoundingBoxMin:&lo max:&hi]); v3("", lo); v3("", hi);
	printf(" sphere %d", [n getBoundingSphereCenter:&c radius:&r]); v3("", c);
	printf(" %s", number(r));
}
static SCNNode *cube(CGFloat w, CGFloat h, CGFloat l) { return [SCNNode nodeWithGeometry:[SCNBox boxWithWidth:w height:h length:l chamferRadius:0]]; }

int main(void)
{
	setvbuf(stdout, NULL, _IOLBF, 0);
	section("a new node", ^{
		SCNNode *n = [SCNNode node];
		parts("", n); m4("pivot", n.pivot); m4("world", n.worldTransform);
		printf("\nhidden %d opacity %s order %ld shadow %d movable %ld category %lu paused %d focus %ld %s", n.hidden, number(n.opacity),
		       (long)n.renderingOrder, n.castsShadow, (long)n.movabilityHint, (unsigned long)n.categoryBitMask, n.paused, (long)n.focusBehavior,
		       plain(n.description).UTF8String);
		printf(" %d %d %d %d %d", n.light == nil, n.constraints == nil, n.filters == nil, n.parentNode == nil, n.childNodes != nil);
	});
	section("rotations", ^{
		SCNNode *n = [SCNNode node];
		n.eulerAngles = SCNVector3Make(.3, .5, .7); parts("euler", n);
		n.eulerAngles = SCNVector3Make(2, .5, -3); parts("large euler", n);
		n.eulerAngles = SCNVector3Make(0, 1.5, 0.4); parts("steep euler", n);
		n.rotation = SCNVector4Make(1, 2, 3, 1.2); parts("rotation", n);
		n.rotation = SCNVector4Make(0, 0, 0, 1.2); parts("no axis", n);
		n.rotation = SCNVector4Make(0, 1, 0, 4); parts("past half", n);
		n.rotation = SCNVector4Make(1, 0, 0, -.5); parts("backwards", n);
		n.orientation = SCNVector4Make(.1, .2, .3, .4); parts("short quaternion", n);
		n.orientation = SCNVector4Make(1, 2, 3, 4); parts("long quaternion", n);
		n.orientation = SCNVector4Make(0, 0, 0, 0); parts("no quaternion", n);
		n.scale = SCNVector3Make(2, 3, 4); n.position = SCNVector3Make(5, 6, 7); n.eulerAngles = SCNVector3Make(.1, .2, .3); parts("all", n);
		n.scale = SCNVector3Make(-2, 3, 4); parts("mirrored", n);
		n.scale = SCNVector3Make(0, 3, 4); parts("flat", n);
	});
	section("matrices", ^{
		SCNNode *n = [SCNNode node];
		SCNMatrix4 m = SCNMatrix4Translate(SCNMatrix4Mult(SCNMatrix4MakeScale(2, 3, 4), SCNMatrix4MakeRotation(.7, 1, 1, 0)), 1, 2, 3);
		n.transform = m; parts("set", n);
		n.transform = SCNMatrix4MakeRotation(3, 1, .2, .1); parts("x turned", n);
		n.transform = SCNMatrix4MakeRotation(3, .1, 1, .2); parts("y turned", n);
		n.transform = SCNMatrix4MakeRotation(3, .1, .2, 1); parts("z turned", n);
		m.m12 += .3; n.transform = m; parts("sheared", n);
		n.position = SCNVector3Make(0, 0, 0); parts("then moved", n);
		n.scale = SCNVector3Make(1, 1, 1); parts("then scaled", n);
		n.transform = SCNMatrix4MakeScale(-1, 1, 1); parts("mirrored", n);
		n.transform = SCNMatrix4MakeScale(0, 1, 1); parts("flat", n);
		n.position = SCNVector3Make(0.1, 1e10, 1.23456789012);
		printf("%.17g %.17g %d", n.position.x, n.position.z, SCNVector3EqualToVector3(n.position, SCNVector3Make(0.1, 1e10, 1.23456789012)));
		n.simdEulerAngles = simd_make_float3(.1f, .2f, .3f);
		v4(" simd", SCNVector4FromFloat4(n.simdOrientation.vector)); m4("", SCNMatrix4FromMat4(n.simdTransform));
	});
	section("functions", ^{
		SCNMatrix4 m = SCNMatrix4Rotate(SCNMatrix4Translate(SCNMatrix4MakeScale(1, 2, 3), 4, 5, 6), .4, 1, 0, 0);
		m4("rotate", m); m4("\nscale", SCNMatrix4Scale(m, 2, 3, 4)); m4("\ninvert", SCNMatrix4Invert(m)); m4("\nsingular", SCNMatrix4Invert(SCNMatrix4MakeScale(0, 1, 1)));
		m4("\nrotation", SCNMatrix4MakeRotation(1.1, 1, 2, 3)); m4("\nno axis", SCNMatrix4MakeRotation(1.1, 0, 0, 0));
		m4("\nglk", SCNMatrix4FromGLKMatrix4(SCNMatrix4ToGLKMatrix4(m)));
		printf("\n%d %d %d %d", SCNMatrix4IsIdentity(SCNMatrix4Identity), SCNMatrix4IsIdentity(SCNMatrix4MakeTranslation(1e-9, 0, 0)),
		       SCNMatrix4EqualToMatrix4(m, m), SCNVector4EqualToVector4(SCNVector4Make(1, 2, 3, 4), SCNVector4Make(1, 2, 3, 5)));
		NSValue *v = [NSValue valueWithSCNVector3:SCNVector3Make(.1, 2, 3)];
		printf(" %s %s %s", v.objCType, [NSValue valueWithSCNVector4:SCNVector4Make(1, 2, 3, 4)].objCType, [NSValue valueWithSCNMatrix4:m].objCType);
		v3("", v.SCNVector3Value); v4("", v.SCNVector4Value); v3("not one", [@5 SCNVector3Value]);
		m4("", [NSValue valueWithSCNMatrix4:m].SCNMatrix4Value);
	});
	section("pivots and the world", ^{
		SCNNode *p = named(@"p"), *n = named(@"n"), *k = named(@"k");
		[p addChildNode:n]; [n addChildNode:k];
		p.position = SCNVector3Make(10, 0, 0); p.eulerAngles = SCNVector3Make(0, 1, 0); p.scale = SCNVector3Make(2, 2, 2);
		n.position = SCNVector3Make(5, 0, 0);
		n.pivot = SCNMatrix4Mult(SCNMatrix4MakeRotation(M_PI_2, 0, 0, 1), SCNMatrix4MakeTranslation(1, 2, 3));
		k.scale = SCNVector3Make(2, 3, 4);
		m4("n", n.worldTransform); m4("\nk", k.worldTransform); v3("\n", n.worldPosition); v4("", n.worldOrientation); v4("", k.worldOrientation);
		n.worldPosition = SCNVector3Make(1, 2, 3); parts("\nworld position", n); v3("", n.worldPosition);
		n.worldOrientation = SCNVector4Make(0, 0, .6, .8); parts("\nworld orientation", n); v4("", n.worldOrientation);
		n.worldTransform = SCNMatrix4MakeTranslation(4, 5, 6); parts("\nworld transform", n); m4("", n.worldTransform);
		n.pivot = SCNMatrix4Identity; p.scale = SCNVector3Make(1, 2, 3); n.eulerAngles = SCNVector3Make(1, .5, .2);
		v3("\nto world", [n convertPosition:SCNVector3Make(1, 2, 3) toNode:nil]); v3("from world", [n convertPosition:SCNVector3Make(1, 2, 3) fromNode:nil]);
		v3("to k", [n convertPosition:SCNVector3Make(1, 2, 3) toNode:k]); v3("from p", [n convertPosition:SCNVector3Make(1, 2, 3) fromNode:p]);
		v3("vector", [n convertVector:SCNVector3Make(1, 2, 3) toNode:nil]); v3("vector", [n convertVector:SCNVector3Make(1, 2, 3) fromNode:p]);
		m4("\n", [n convertTransform:SCNMatrix4MakeRotation(1, 1, 0, 0) toNode:nil]); m4("\n", [n convertTransform:SCNMatrix4MakeRotation(1, 1, 0, 0) fromNode:p]);
		v3("\nup", n.worldUp); v3("right", n.worldRight); v3("front", n.worldFront); v3("|", SCNNode.localUp); v3("", SCNNode.localRight); v3("", SCNNode.localFront);
		n.worldOrientation = SCNVector4Make(0, .6, 0, .8); v4("\nuneven parent", n.orientation); v4("", n.worldOrientation);
	});
	section("looking and moving", ^{
		SCNNode *p = named(@"p"), *n = named(@"n");
		[p addChildNode:n];
		p.position = SCNVector3Make(10, 0, 0); p.eulerAngles = SCNVector3Make(0, 1, 0); p.scale = SCNVector3Make(2, 2, 2);
		n.position = SCNVector3Make(1, 1, 1);
		digits = 2;
		[n lookAt:SCNVector3Make(4, 2, 0)]; v3("", n.worldFront); v3("", n.position); v3("", n.scale);
		SCNVector4 before = n.orientation;
		[n lookAt:n.worldPosition]; printf(" same %d", SCNVector4EqualToVector4(before, n.orientation));
		[n lookAt:SCNVector3Make(0, 9, 0) up:SCNVector3Make(0, 1, 0) localFront:SCNVector3Make(1, 0, 0)]; v3("\nby its right", n.worldFront); v3("", n.worldRight); v3("", n.worldUp);
		[n lookAt:SCNVector3Make(3, 1, 0) up:SCNVector3Make(0, 0, 1) localFront:SCNVector3Make(1, 1, 0)]; v3("\nby its corner", n.worldFront); v3("", n.worldRight); v3("", n.worldUp);
		digits = 5;
		n.eulerAngles = SCNVector3Make(.3, .4, .5);
		[n localTranslateBy:SCNVector3Make(1, 2, 3)]; parts("\ntranslated", n);
		[n localRotateBy:SCNVector4Make(0, .6, 0, .8)]; parts("rotated", n);
		[n rotateBy:SCNVector4Make(.6, 0, 0, .8) aroundTarget:SCNVector3Make(0, 1, 0)]; parts("around", n);
	});
	section("the hierarchy", ^{
		SCNNode *a = named(@"a"), *b = named(@"b"), *c = named(@"c"), *d = named(@"d"), *o = named(@"o");
		[a addChildNode:b]; [a addChildNode:c]; [a insertChildNode:d atIndex:1]; children(a);
		[a addChildNode:b]; [a insertChildNode:c atIndex:0]; [a insertChildNode:nil atIndex:0]; [a addChildNode:nil]; [a addChildNode:a]; children(a);
		@try { [a insertChildNode:named(@"e") atIndex:99]; } @catch (NSException *e) { printf(" %s", e.name.UTF8String); }
		[o addChildNode:b]; children(a); children(o); printf(" %d", b.parentNode == o);
		[a replaceChildNode:c with:named(@"z")]; children(a); [a replaceChildNode:c with:named(@"y")]; children(a);
		[a replaceChildNode:d with:a.childNodes.lastObject]; children(a);
		[a.childNodes.firstObject removeFromParentNode]; children(a); [b removeFromParentNode]; [b removeFromParentNode]; printf(" %d", b.parentNode == nil);
		[a addChildNode:b]; [b addChildNode:c]; [c addChildNode:a]; printf(" circle %d %lu", a.parentNode == nil, (unsigned long)c.childNodes.count);
	});
	section("searches", ^{
		SCNNode *r = named(@"r"), *a = named(@"a"), *b = named(@"b"), *c = named(@"c"), *deep = named(@"t"), *late = named(@"t"), *direct = named(@"t");
		[r addChildNode:a]; [r addChildNode:b]; [a addChildNode:c]; [c addChildNode:deep]; [b addChildNode:late];
		printf("%d", [r childNodeWithName:@"t" recursively:YES] == deep);
		[r addChildNode:direct];
		printf(" %d %d %d %d", [r childNodeWithName:@"t" recursively:YES] == direct, [r childNodeWithName:@"t" recursively:NO] == direct,
		       [r childNodeWithName:@"r" recursively:YES] == nil, [r childNodeWithName:nil recursively:YES] == nil);
		__block int seen = 0;
		NSArray *found = [r childNodesPassingTest:^BOOL(SCNNode *n, BOOL *stop) { printf(" %s", n.name.UTF8String); *stop = ++seen == 3; return YES; }];
		printf(" %lu |", (unsigned long)found.count);
		[r enumerateHierarchyUsingBlock:^(SCNNode *n, BOOL *stop) { printf(" %s", n.name.UTF8String); *stop = n == b; }];
		printf(" |"); [r enumerateChildNodesUsingBlock:^(SCNNode *n, BOOL *stop) { printf(" %s", n.name.UTF8String); }];
	});
	section("descriptions", ^{
		SCNNode *a = named(@"a");
		[a addChildNode:named(@"")]; printf("%s %s", plain(a.description).UTF8String, plain(a.childNodes.firstObject.description).UTF8String);
		[a addChildNode:[SCNNode node]]; a.position = SCNVector3Make(1, 2, 3); a.rotation = SCNVector4Make(0, 1, 0, 1); a.scale = SCNVector3Make(2, 2, 2);
		printf("\n%s", plain(a.description).UTF8String);
	});
	section("limits and the app's values", ^{
		SCNNode *n = [SCNNode node];
		n.opacity = 3; printf("%s", number(n.opacity)); n.opacity = -1; printf(" %s", number(n.opacity));
		[n setValue:@3 forKey:@"custom"]; printf(" %s %s", [[n valueForKey:@"custom"] description].UTF8String, [[n valueForKey:@"nothing"] description].UTF8String);
		[n setValue:@.25 forKey:@"opacity"]; [n setValue:[NSValue valueWithSCNVector3:SCNVector3Make(1, 2, 3)] forKey:@"position"]; printf(" %s", number(n.opacity)); v3("", n.position);
		printf(" %s", [[n valueForKey:@"position"] description].UTF8String);
		@try { [n setValue:@7 forKeyPath:@"position.x"]; } @catch (NSException *e) { printf(" %s", e.name.UTF8String); }
	});
	section("clones", ^{
		SCNNode *a = named(@"a"), *b = named(@"b");
		[a addChildNode:b]; [a setValue:@3 forKey:@"custom"];
		a.paused = YES; a.hidden = YES; a.opacity = .5; a.renderingOrder = 3; a.categoryBitMask = 6; a.focusBehavior = SCNNodeFocusBehaviorFocusable; a.castsShadow = NO;
		a.movabilityHint = SCNMovabilityHintMovable; a.pivot = SCNMatrix4MakeTranslation(1, 2, 3);
		SCNMatrix4 m = SCNMatrix4Identity; m.m21 = .5; a.transform = m;
		SCNVector3 lo = { 0, 0, 0 }, hi = { 1, 1, 1 }; [a setBoundingBoxMin:&lo max:&hi];
		SCNNode *c = [a clone], *e = [a copy];
		children(c); children(e); printf(" %d %d", c.childNodes.firstObject == b, c.parentNode == nil);
		printf(" %d %d %s %ld %lu %ld %d %ld %s", c.paused, c.hidden, number(c.opacity), (long)c.renderingOrder, (unsigned long)c.categoryBitMask, (long)c.focusBehavior, c.castsShadow,
		       (long)c.movabilityHint, [[c valueForKey:@"custom"] description].UTF8String);
		m4("", c.pivot); m4("", c.transform); c.hidden = NO; box(c);
	});
	section("bounds", ^{
		SCNNode *r = named(@"r"); box(r); puts("");
		SCNNode *k = cube(1, 2, 3); k.position = SCNVector3Make(5, 0, 0); [r addChildNode:k]; box(r); puts("");
		k.eulerAngles = SCNVector3Make(0, 0, M_PI_4); box(r); box(k); puts("");
		SCNVector3 lo = { -1, -1, -1 }, hi = { 1, 1, 1 };
		[r setBoundingBoxMin:&lo max:&hi]; box(r); [r setBoundingBoxMin:NULL max:NULL]; box(r); puts("");
		k.hidden = YES; box(r); k.hidden = NO; r.hidden = YES; box(r); r.hidden = NO; puts("");
		for (int i = 1; i < 4; i++) { SCNNode *n = cube(1 + i, 1, 1); n.position = SCNVector3Make(4 * i, i, 0); n.scale = SCNVector3Make(1, 2, i); [r addChildNode:n]; box(r); puts(""); }
		k.pivot = SCNMatrix4MakeTranslation(9, 0, 0); box(r); r.geometry = [SCNBox new]; r.eulerAngles = SCNVector3Make(1, 1, 1); puts(""); box(r);
	});
	section("transactions", ^{
		[SCNTransaction flush];
		printf("%s %d %d %d", number(SCNTransaction.animationDuration), SCNTransaction.animationTimingFunction == nil, SCNTransaction.disableActions, SCNTransaction.completionBlock == nil);
		[SCNTransaction begin]; printf(" in %s", number(SCNTransaction.animationDuration));
		SCNTransaction.animationDuration = 2; SCNTransaction.disableActions = YES; [SCNTransaction setValue:@1 forKey:@"q"]; printf(" %s", [[SCNTransaction valueForKey:@"q"] description].UTF8String);
		[SCNTransaction begin]; printf(" nested %s %d %s", number(SCNTransaction.animationDuration), SCNTransaction.disableActions, [[SCNTransaction valueForKey:@"q"] description].UTF8String);
		[SCNTransaction commit]; [SCNTransaction commit]; printf(" out %s", number(SCNTransaction.animationDuration)); [SCNTransaction commit];
		SCNNode *a = named(@"a"); SCNNode *p = a.presentationNode;
		printf(" same %d %d %d", a.presentationNode == p, p.presentationNode == p, p != a);
		a.position = SCNVector3Make(1, 2, 3); v3("", p.position); [SCNTransaction flush]; v3("flushed", p.position);
		[SCNTransaction begin]; SCNTransaction.animationDuration = 0; a.position = SCNVector3Make(2, 2, 3); v3("", p.position);
		[SCNTransaction begin]; SCNTransaction.animationDuration = 0; a.scale = SCNVector3Make(2, 2, 2); [SCNTransaction commit]; v3("inner", p.position); v3("", p.scale);
		[SCNTransaction commit]; v3("committed", p.position); v3("", p.scale);
		SCNTransaction.animationDuration = 0; a.opacity = .5; CFRunLoopRunInMode(kCFRunLoopDefaultMode, .05, false); printf(" turned %s", number(p.opacity));
		p.position = SCNVector3Zero; p.hidden = YES; v3("unchanged", a.position); printf(" %d %s %lu %d", a.hidden, p.name.UTF8String, (unsigned long)p.childNodes.count, p.parentNode == nil);
		[SCNTransaction begin]; SCNTransaction.completionBlock = ^{ printf(" done %d", NSThread.isMainThread); }; [SCNTransaction commit];
		printf(" after"); CFRunLoopRunInMode(kCFRunLoopDefaultMode, .2, false);
	});
	section("archives", ^{
		SCNNode *r = named(@"root"), *k = named(@"kid");
		[r addChildNode:k]; r.position = SCNVector3Make(1, 2, 3); r.eulerAngles = SCNVector3Make(.1, .2, .3);
		k.opacity = .25; k.hidden = YES; k.pivot = SCNMatrix4MakeTranslation(1, 0, 0); k.categoryBitMask = 9; k.rotation = SCNVector4Make(0, 1, 0, 2); k.focusBehavior = SCNNodeFocusBehaviorFocusable;
		k.paused = YES; [k setValue:@3 forKey:@"custom"]; SCNVector3 lo = { 0, 0, 0 }, hi = { 1, 2, 3 }; [k setBoundingBoxMin:&lo max:&hi];
		showArchive(r);
		SCNNode *b = again(r); parts("read", b); parts("kid", b.childNodes.firstObject); children(b); printf(" %d", b.childNodes.firstObject.parentNode == b);
		b = b.childNodes.firstObject; m4("", b.pivot); b.hidden = NO; box(b); printf(" %s %d %s %lu\n", number(b.opacity), b.hidden, [[b valueForKey:@"custom"] description].UTF8String, (unsigned long)b.categoryBitMask);
		SCNMatrix4 m = SCNMatrix4Identity; m.m21 = .5; r.transform = m; r.name = nil; [k removeFromParentNode]; showArchive(r); m4("sheared", ((SCNNode *)again(r)).transform);
	});
	return 0;
}
