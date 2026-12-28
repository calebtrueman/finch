/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* SpriteKit's joints and pinned bodies, over time. Runs on Apple's framework and on Finch's; the
 * output is compared. */
#include "spritekit-physics.h"

static SKNode *A, *B;
static SKScene *S;

static void two(double gravity)
{
	S = newScene(gravity);
	A = put(S, box(40, 40), 0, 500), B = put(S, box(40, 40), 100, 500);
	A.physicsBody.dynamic = NO;
}

static void watch(SKPhysicsJoint *j, int frames)
{
	for (int i = 1; i <= frames; i++) {
		frame(1 / 60.);
		if (i % 10 == 0) where("b", B);
	}
	P("  pulls %.3f %.3f turns %.3f\n", r3(j.reactionForce.dx), r3(j.reactionForce.dy), r3(j.reactionTorque));
}

static void archive(id j) { puts([[archived(j) dictionaryWithValuesForKeys:[[archived(j).allKeys sortedArrayUsingSelector:@selector(compare:)] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"not self beginswith '_body'"]]] description].UTF8String); }

int main(void)
{
	@autoreleasepool {
		setUp();
		grain = 10;
		for (int k = 0; k < 4; k++) {
			P("--- pin %d\n", k);
			two(-9.6);
			SKPhysicsJointPin *j = [SKPhysicsJointPin jointWithBodyA:A.physicsBody bodyB:B.physicsBody anchor:CGPointMake(20, 500)];
			if (k == 0) P("%s limits %d %g %g friction %g speed %g; joined %d %d\n", class_getName(j.class), j.shouldEnableLimits, j.lowerAngleLimit, j.upperAngleLimit, j.frictionTorque, j.rotationSpeed, j.bodyA == A.physicsBody, j.bodyB == B.physicsBody);
			if (k == 1) j.shouldEnableLimits = YES, j.lowerAngleLimit = -.5, j.upperAngleLimit = .25;
			if (k == 2) j.frictionTorque = .3;
			if (k == 3) j.frictionTorque = 50, j.rotationSpeed = 2;
			[S.physicsWorld addJoint:j];
			P("joints %lu %lu\n", (unsigned long)A.physicsBody.joints.count, (unsigned long)B.physicsBody.joints.count);
			watch(j, 60);
			if (k == 0) j.shouldEnableLimits = YES, j.lowerAngleLimit = -1, j.upperAngleLimit = 1, watch(j, 30);
			if (k == 1) archive(j);
		}
		puts("--- fixed");
		two(-9.6);
		SKPhysicsJoint *f = [SKPhysicsJointFixed jointWithBodyA:A.physicsBody bodyB:B.physicsBody anchor:CGPointMake(20, 500)];
		[S.physicsWorld addJoint:f];
		watch(f, 30);
		archive(f);
		for (int k = 0; k < 2; k++) {
			P("--- spring %d\n", k);
			two(-9.6);
			SKPhysicsJointSpring *j = [SKPhysicsJointSpring jointWithBodyA:A.physicsBody bodyB:B.physicsBody anchorA:CGPointMake(0, 500) anchorB:CGPointMake(100, 500)];
			if (k == 0) P("damping %g frequency %g\n", j.damping, j.frequency);
			if (k == 1) j.frequency = 2, j.damping = .3;
			[S.physicsWorld addJoint:j];
			watch(j, 60);
			archive(j);
		}
		for (int k = 0; k < 2; k++) {
			P("--- sliding %d\n", k);
			two(-9.6);
			SKPhysicsJointSliding *j = [SKPhysicsJointSliding jointWithBodyA:A.physicsBody bodyB:B.physicsBody anchor:CGPointMake(50, 500) axis:CGVectorMake(1, -1)];
			if (k == 0) P("limits %d %g %g\n", j.shouldEnableLimits, j.lowerDistanceLimit, j.upperDistanceLimit);
			if (k == 1) j.shouldEnableLimits = YES, j.lowerDistanceLimit = -10, j.upperDistanceLimit = 60;
			[S.physicsWorld addJoint:j];
			watch(j, 40);
			archive(j);
		}
		puts("--- limit");
		two(-9.6);
		SKPhysicsJointLimit *l = [SKPhysicsJointLimit jointWithBodyA:A.physicsBody bodyB:B.physicsBody anchorA:CGPointMake(0, 500) anchorB:CGPointMake(100, 500)];
		P("length %g\n", l.maxLength);
		l.maxLength = 130;
		[S.physicsWorld addJoint:l];
		watch(l, 60);
		archive(l);

		@try {
			[S.physicsWorld addJoint:l];
		} @catch (NSException *e) {
			P("twice: %d\n", [e.reason hasSuffix:@"already exists in a world"]);
		}
		[S.physicsWorld removeJoint:l];
		P("joints %lu\n", (unsigned long)B.physicsBody.joints.count);
		frame(1 / 60.), where("free", B);
		[S.physicsWorld addJoint:l];
		[S.physicsWorld removeAllJoints];
		P("joints %lu\n", (unsigned long)B.physicsBody.joints.count);

		puts("--- pinned");
		S = newScene(-9.8);
		SKPhysicsBody *b = box(20, 100);
		b.pinned = YES;
		B = put(S, b, 0, 100);
		b.angularVelocity = 2;
		for (int i = 0; i < 3; i++) frame(1 / 60.), where("turns", B);
		P("joints %lu\n", (unsigned long)b.joints.count);
		S = newScene(-9.8);
		b = box(20, 100);
		b.pinned = YES, b.allowsRotation = NO;
		B = put(S, b, 0, 100);
		b.angularVelocity = 2;
		for (int i = 0; i < 2; i++) frame(1 / 60.), where("held", B);
		S = newScene(-9.8);
		SKPhysicsBody *a = box(40, 40);
		A = put(S, a, 0, 100);
		b = box(20, 100);
		b.pinned = YES;
		B = put(A, b, 30, 0);
		a.velocity = CGVectorMake(100, 0);
		for (int i = 0; i < 4; i++) frame(1 / 60.), where("parent", A), where("child", B);
	}
	return 0;
}
