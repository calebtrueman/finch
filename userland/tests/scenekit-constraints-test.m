/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* SceneKit's constraints at work: what a frame makes of the nodes that have them. The same on macOS and on Finch. */
#include "scenekit-print.h"
#import <Metal/Metal.h>

static SCNRenderer *renderer;
static double now = 100;
static SCNNode *at(SCNNode *parent, double x, double y, double z)
{
	SCNNode *n = [SCNNode node]; n.position = SCNVector3Make(x, y, z); [parent addChildNode:n];
	return n;
}
static SCNNode *fresh(void)
{
	SCNScene *s = [SCNScene scene]; renderer.scene = s; renderer.pointOfView = nil;
	return s.rootNode;
}
static void step(double time) { [SCNTransaction flush]; now += time; [renderer updateAtTime:now]; }
static void shown(const char *name, SCNNode *n)
{
	SCNNode *p = n.presentationNode; SCNQuaternion q = p.worldOrientation;
	if (q.w < -1e-4 || (fabs(q.w) <= 1e-4 && q.x + q.y + q.z < 0)) q = SCNVector4Make(-q.x, -q.y, -q.z, -q.w);	/* the same turn */
	printf("%s", name); v3("", p.worldPosition); v4("", q); v3("", p.scale); puts("");
}
/* (what a constraint did stays until the node is moved) */
static void home(SCNNode *n)
{
	SCNMatrix4 m = n.transform; SCNVector3 s = n.scale;
	n.transform = SCNMatrix4MakeTranslation(99, 99, 99); [SCNTransaction flush]; n.transform = m; n.scale = s;
}
static void one(const char *name, SCNNode *n, SCNConstraint *c) { home(n); n.constraints = @[ c ]; step(.1); shown(name, n); }

int main(void)
{
	setvbuf(stdout, NULL, _IOLBF, 0); digits = 3;
	renderer = [SCNRenderer rendererWithDevice:MTLCreateSystemDefaultDevice() options:nil];
	section("look at", ^{
		SCNNode *root = fresh(), *target = at(root, 3, 4, 5), *n = at(root, 1, 1, 1), *parent = at(root, 1, 2, 3), *child; parent.eulerAngles = SCNVector3Make(.3, .5, .7); child = at(parent, 1, 0, 0);
		one("plain", n, [SCNLookAtConstraint lookAtConstraintWithTarget:target]); one("in a parent", child, [SCNLookAtConstraint lookAtConstraintWithTarget:target]); shown("again", n); v4("the node's own", n.orientation); puts("");
		SCNLookAtConstraint *c = [SCNLookAtConstraint lookAtConstraintWithTarget:target]; c.gimbalLockEnabled = YES; one("gimbal lock", n, c); one("in a parent", child, c); c = [SCNLookAtConstraint lookAtConstraintWithTarget:target]; c.targetOffset = SCNVector3Make(1, -2, 0); one("offset", n, c); c = [SCNLookAtConstraint lookAtConstraintWithTarget:target]; c.localFront = SCNVector3Make(0, 1, 0); one("front", n, c);
		c = [SCNLookAtConstraint lookAtConstraintWithTarget:target]; c.worldUp = SCNVector3Make(1, 0, 0); one("up", n, c); c.gimbalLockEnabled = YES; one("up, gimbal lock", n, c); c = [SCNLookAtConstraint lookAtConstraintWithTarget:target]; c.influenceFactor = .5;
		for (int gimbal = 0; gimbal < 2; gimbal++) for (int incremental = 0; incremental < 2; incremental++) {
			c.gimbalLockEnabled = gimbal; c.incremental = incremental; c.enabled = YES; c.influenceFactor = .5; one("half", n, c); step(.1); shown("half again", n); step(.1); shown("and again", n); c.influenceFactor = 1; step(.1); shown("whole", n); c.influenceFactor = 0; step(.1); shown("not at all", n); c.enabled = NO; step(.1); shown("off", n);
		}
		c = [SCNLookAtConstraint lookAtConstraintWithTarget:target]; n.constraints = @[ c ]; target.position = SCNVector3Make(-3, 1, 1); step(.1); shown("moved", n); n.eulerAngles = SCNVector3Make(0, 0, 1); step(.1); shown("rolled", n); c.gimbalLockEnabled = YES; step(.1); shown("rolled, gimbal lock", n); n.scale = SCNVector3Make(1, 2, 3); step(.1); shown("scaled", n); one("nil", n, [SCNLookAtConstraint lookAtConstraintWithTarget:nil]); n.constraints = nil; step(.1); shown("none", n);
	});
	section("billboard", ^{
		SCNNode *root = fresh(), *n = at(root, 1, 1, 1), *eye = at(root, 5, 3, 9); eye.camera = [SCNCamera camera]; eye.eulerAngles = SCNVector3Make(.2, .4, .1); SCNBillboardConstraint *c = [SCNBillboardConstraint billboardConstraint]; one("no eye", n, c); renderer.pointOfView = eye; step(.1); shown("all", n);
		for (int i = 0; i < 8; i++) { c.freeAxes = (SCNBillboardAxis)i; step(.1); char name[8]; snprintf(name, 8, "%d", i); shown(name, n); } n.eulerAngles = SCNVector3Make(.5, 0, 0); n.scale = SCNVector3Make(1, 2, 3); step(.1); shown("turned", n);
	});
	section("transforms", ^{
		SCNNode *root = fresh(), *parent = at(root, 1, 2, 3), *n = at(parent, 1, 0, 0); parent.eulerAngles = SCNVector3Make(0, 1, 0); parent.scale = SCNVector3Make(2, 2, 2);
		for (int world = 0; world < 2; world++) {
			one("transform", n, [SCNTransformConstraint transformConstraintInWorldSpace:world withBlock:^(SCNNode *node, SCNMatrix4 m) { printf("%d", node == n); m4("", m); puts(""); return SCNMatrix4Translate(m, 1, 1, 1); }]); one("position", n, [SCNTransformConstraint positionConstraintInWorldSpace:world withBlock:^(SCNNode *node, SCNVector3 p) { v3("is", p); puts(""); return SCNVector3Make(p.x * 2, 1, p.z); }]);
			one("orientation", n, [SCNTransformConstraint orientationConstraintInWorldSpace:world withBlock:^(SCNNode *node, SCNQuaternion q) { v4("is", q); puts(""); return SCNVector4Make(0, 0, 1, 0); }]);
		}
		SCNConstraint *up = [SCNTransformConstraint positionConstraintInWorldSpace:NO withBlock:^(SCNNode *node, SCNVector3 p) { return SCNVector3Make(p.x, p.y + 1, p.z); }]; SCNConstraint *twice = [SCNTransformConstraint positionConstraintInWorldSpace:NO withBlock:^(SCNNode *node, SCNVector3 p) { return SCNVector3Make(p.x, p.y * 2, p.z); }];
		n.constraints = @[ up, twice ]; step(.1); shown("in order", n); step(.1); shown("again", n); up.influenceFactor = .5; step(.1); shown("half", n); [n addAnimation:({ CABasicAnimation *a = [CABasicAnimation animationWithKeyPath:@"position.y"]; a.fromValue = @5; a.toValue = @5; a.duration = 9; a; }) forKey:@"a"]; step(.1); shown("on an animation", n); step(.1); shown("and again", n); up.incremental = twice.incremental = NO; step(.1); shown("each time anew", n); step(.1); shown("and again", n);
	});
	section("replicator", ^{
		SCNNode *root = fresh(), *target = at(root, 3, 4, 5), *parent = at(root, 1, 2, 3), *n = at(parent, 1, 0, 0); target.eulerAngles = SCNVector3Make(.3, .5, .7); target.scale = SCNVector3Make(2, 3, 4); parent.eulerAngles = SCNVector3Make(0, 1, 0); parent.scale = SCNVector3Make(2, 2, 2); SCNReplicatorConstraint *c = [SCNReplicatorConstraint replicatorConstraintWithTarget:target];
		one("all", n, c); c.replicatesOrientation = NO; step(.1); shown("no orientation", n); c.replicatesPosition = NO; step(.1); shown("scale", n); c.replicatesScale = NO; c.replicatesPosition = YES; step(.1); shown("position", n); c.positionOffset = SCNVector3Make(1, 0, 0); step(.1); shown("offset", n); c.replicatesScale = c.replicatesOrientation = YES; c.scaleOffset = SCNVector3Make(2, 1, 1); c.orientationOffset = SCNVector4Make(0, 0, 1, 0); step(.1); shown("all offsets", n); c.influenceFactor = .5; step(.1); shown("half", n);
	});
	section("distance", ^{
		SCNNode *root = fresh(), *target = at(root, 0, 0, 0), *n = at(root, 3, 4, 0); SCNDistanceConstraint *c = [SCNDistanceConstraint distanceConstraintWithTarget:target]; one("free", n, c); c.maximumDistance = 2; step(.1); shown("not further", n); c.minimumDistance = 1; step(.1); shown("again", n); c.maximumDistance = 20; c.minimumDistance = 10; step(.1); shown("not nearer", n); c.influenceFactor = .5; step(.1); shown("half", n); c.influenceFactor = 1; target.position = SCNVector3Make(30, 0, 0); step(.1); shown("away", n);
	});
	section("acceleration", ^{
		SCNNode *root = fresh(), *n = at(root, 0, 0, 0);
		for (int k = 0; k < 7; k++) {
			SCNAccelerationConstraint *c = [SCNAccelerationConstraint accelerationConstraint]; c.damping = k == 0 ? .1 : k == 5 ? .5 : 0; if (k == 1) c.maximumLinearVelocity = 5; if (k > 1) c.maximumLinearAcceleration = 20; if (k == 3) c.decelerationDistance = 2; if (k >= 4) c.decelerationDistance = 4; if (k == 6) c.maximumLinearVelocity = 6;
			n.position = SCNVector3Zero; n.constraints = @[ c ]; step(.1); for (int i = 0; i < 14; i++) { n.position = SCNVector3Make(8, i * 1e-3, 3); step(i & 1 ? .05 : .1); SCNVector3 p = n.presentationNode.position; printf(" %s/%s", number(p.x), number(p.z)); } puts("");
		}
	});
	section("a chain", ^{
		digits = 2;	/* it's an approximation */
		SCNNode *root = fresh(), *a = at(root, 0, 0, 0), *b = at(a, 0, 2, 0), *c = at(b, 0, 2, 0), *end = at(c, 0, 1, 0); SCNIKConstraint *k = [SCNIKConstraint inverseKinematicsConstraintWithChainRootNode:a]; k.targetPosition = SCNVector3Make(2, 2, 1); end.constraints = @[ k ];
		void (^chain)(const char *) = ^(const char *name) { step(.1); printf("%s\n", name); for (SCNNode *n in @[ a, b, c, end ]) shown(" ", n); }; chain("reaches"); chain("again"); k.targetPosition = SCNVector3Make(2, 2, 3); chain("moves");
		void (^bent)(const char *, SCNNode *, double, SCNVector3, double) = ^(const char *name, SCNNode *joint, double most, SCNVector3 target, double much) {
			for (SCNNode *n in @[ a, b, c, end ]) home(n);
			SCNIKConstraint *new = [SCNIKConstraint inverseKinematicsConstraintWithChainRootNode:a]; new.targetPosition = target; new.influenceFactor = much; if (joint) [new setMaxAllowedRotationAngle:most forJoint:joint]; end.constraints = @[ new ]; chain(name); chain("again");
		};
		bent("too far", nil, 0, SCNVector3Make(9, 1, 0), 1); bent("stiff", b, 30, SCNVector3Make(9, -7, 0), 1); bent("stiff above", c, 30, SCNVector3Make(0, 2, 2), 1); bent("half", nil, 0, SCNVector3Make(2, 2, 1), .5);
	});
	section("the order", ^{
		SCNNode *root = fresh(), *n = at(root, 0, 1, 0), *below = at(n, 0, 0, 0); SCNConstraint *(^says)(const char *) = ^(const char *name) { return [SCNTransformConstraint positionConstraintInWorldSpace:NO withBlock:^(SCNNode *node, SCNVector3 p) { printf("%s ", name); return p; }]; };
		n.constraints = @[ says("one"), says("two") ]; below.constraints = @[ says("below") ]; step(.1); n.constraints = @[ says("later") ]; step(.1); n.paused = YES; step(.1); printf("| "); n.hidden = YES; step(.1);
	});
	return 0;
}
