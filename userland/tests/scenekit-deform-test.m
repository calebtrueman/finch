/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* SceneKit's constraints, morphers, skinners and flattened nodes: values, copies and archives. The same on macOS and on Finch. */
#include "scenekit-print.h"

#define TRY(...) @try { __VA_ARGS__; } @catch (NSException *x) { printf(" %s", x.name.UTF8String); }

int main(void)
{
	setvbuf(stdout, NULL, _IOLBF, 0);
	SCNNode *t = [SCNNode node];
	t.name = @"t";
	section("constraints", ^{
		for (SCNConstraint *c in @[ [SCNConstraint new], [SCNLookAtConstraint lookAtConstraintWithTarget:nil], [SCNBillboardConstraint billboardConstraint],
			[SCNTransformConstraint transformConstraintInWorldSpace:YES withBlock:^(SCNNode *n, SCNMatrix4 m) { return m; }],
			[SCNTransformConstraint positionConstraintInWorldSpace:NO withBlock:^(SCNNode *n, SCNVector3 p) { return p; }],
			[SCNTransformConstraint orientationConstraintInWorldSpace:NO withBlock:^(SCNNode *n, SCNQuaternion q) { return q; }],
			[SCNIKConstraint inverseKinematicsConstraintWithChainRootNode:t], [SCNDistanceConstraint distanceConstraintWithTarget:t], [SCNReplicatorConstraint replicatorConstraintWithTarget:t],
			[SCNAccelerationConstraint accelerationConstraint], [SCNSliderConstraint sliderConstraint], [SCNAvoidOccluderConstraint avoidOccluderConstraintWithTarget:t] ]) {
			printf("%s %d %d %s\n", plain(c.description).UTF8String, c.enabled, c.incremental, number(c.influenceFactor));
			showArchive(c);
		}
	});
	section("their values", ^{
		SCNSliderConstraint *s = [SCNSliderConstraint sliderConstraint]; printf("%lu %s", (unsigned long)s.collisionCategoryBitMask, number(s.radius)); v3("", s.offset); s.collisionCategoryBitMask = 6; s.offset = SCNVector3Make(1, 2, 3); s.radius = 4; showArchive([s copy]); showArchive(again(s));
		SCNAvoidOccluderConstraint *o = [SCNAvoidOccluderConstraint avoidOccluderConstraintWithTarget:nil]; printf("%lu %s %d\n", (unsigned long)o.occluderCategoryBitMask, number(o.bias), o.delegate == nil);
		SCNAccelerationConstraint *a = [SCNAccelerationConstraint accelerationConstraint]; printf("%d %d %s %s\n", a.maximumLinearAcceleration == FLT_MAX, a.maximumLinearVelocity == FLT_MAX, number(a.damping), number(a.decelerationDistance));
		SCNDistanceConstraint *d = [SCNDistanceConstraint distanceConstraintWithTarget:nil]; printf("%s %d\n", number(d.minimumDistance), d.maximumDistance == FLT_MAX);
		SCNIKConstraint *k = [SCNIKConstraint inverseKinematicsConstraintWithChainRootNode:t]; printf("%s %d", number([k maxAllowedRotationAngleForJoint:t]), k.chainRootNode == t); v3("", k.targetPosition);
		[k setMaxAllowedRotationAngle:30 forJoint:t]; k.targetPosition = SCNVector3Make(4, 5, 6); showArchive(k);	/* macOS never comes back from reading one of these */
		SCNLookAtConstraint *l = [SCNLookAtConstraint lookAtConstraintWithTarget:t]; v3("", l.targetOffset); v3("", l.localFront); v3("", l.worldUp); l.gimbalLockEnabled = YES; l.localFront = SCNVector3Make(0, 1, 0); l.influenceFactor = .5; l.enabled = NO; showArchive(l); showArchive([l copy]); printf("%d\n", ((SCNLookAtConstraint *)[l copy]).target == t);
		SCNReplicatorConstraint *r = [SCNReplicatorConstraint replicatorConstraintWithTarget:t]; v3("", r.positionOffset); v4("", r.orientationOffset); v3("", r.scaleOffset); r.replicatesScale = NO; r.orientationOffset = SCNVector4Make(1, 0, 0, 0); showArchive(again(r)); showArchive([r copy]);
		SCNBillboardConstraint *b = [SCNBillboardConstraint billboardConstraint]; b.freeAxes = SCNBillboardAxisY; b = again(b); printf("%lu", (unsigned long)b.freeAxes);
	});
	section("morphers", ^{
		SCNMorpher *m = [SCNMorpher new]; printf("%s %lu %lu %ld %d\n", plain(m.description).UTF8String, (unsigned long)m.targets.count, (unsigned long)m.weights.count, (long)m.calculationMode, m.unifiesNormals); showArchive(m);
		SCNGeometry *a = [SCNGeometry geometry], *b = [SCNGeometry geometry]; a.name = @"a"; b.name = @"b"; m.targets = @[ a, b ];
		void (^all)(void) = ^{ for (NSNumber *w in m.weights) printf(" %s", number(w.doubleValue)); puts(""); };
		printf("%d", m.targets[0] == a); all(); [m setWeight:.5 forTargetAtIndex:1]; [m setWeight:.25 forTargetNamed:@"a"]; all();
		printf("%s %s %s %s\n", number([m weightForTargetAtIndex:0]), number([m weightForTargetAtIndex:7]), number([m weightForTargetNamed:@"b"]), number([m weightForTargetNamed:@"z"]));
		TRY([m setWeight:2 forTargetAtIndex:9]); all(); m.weights = @[ @1 ]; all(); m.weights = @[ @1, @2, @3 ]; all(); m.calculationMode = SCNMorpherCalculationModeAdditive; m.unifiesNormals = YES; showArchive(m);
		SCNMorpher *r = again(m); printf("%lu %ld %d %lu\n", (unsigned long)r.targets.count, (long)r.calculationMode, r.unifiesNormals, (unsigned long)r.weights.count);
		[m setValue:@.3 forKeyPath:@"weights[1]"]; [m setValue:@.4 forKeyPath:@"weights[\"a\"]"]; all(); printf("%s\n", number([[m valueForKeyPath:@"weights[1]"] doubleValue])); m.targets = @[]; all(); m.weights = @[]; all();
		SCNNode *n = [SCNNode node]; m.targets = @[ a ]; n.morpher = m; SCNNode *c = [n clone]; printf("%d %d", c.morpher == m, c.morpher.targets[0] == a);
	});
	section("skinners", ^{
		SCNNode *o = [SCNNode node], *x = [SCNNode node], *y = [SCNNode node]; x.name = @"x"; y.name = @"y"; [o addChildNode:x]; [x addChildNode:y];
		static float w[] = { 1, 0, .5, .5, 1, 0 }; static short i[] = { 0, 1, 0, 1, 0, 1 }; static SCNVector3 v[] = { { 0, 0, 0 }, { 0, 1, 0 }, { 1, 0, 0 } };
		SCNGeometrySource *bw = [SCNGeometrySource geometrySourceWithData:[NSData dataWithBytes:w length:24] semantic:SCNGeometrySourceSemanticBoneWeights vectorCount:3 floatComponents:YES componentsPerVector:2 bytesPerComponent:4 dataOffset:0 dataStride:8];
		SCNGeometrySource *bi = [SCNGeometrySource geometrySourceWithData:[NSData dataWithBytes:i length:12] semantic:SCNGeometrySourceSemanticBoneIndices vectorCount:3 floatComponents:NO componentsPerVector:2 bytesPerComponent:2 dataOffset:0 dataStride:4];
		SCNGeometrySource *vs = [SCNGeometrySource geometrySourceWithVertices:v count:3]; SCNGeometry *g = [SCNGeometry geometryWithSources:@[ vs ] elements:@[]]; g.materials = @[];
		NSArray *inverse = @[ [NSValue valueWithSCNMatrix4:SCNMatrix4Identity], [NSValue valueWithSCNMatrix4:SCNMatrix4MakeTranslation(0, -1, 0)] ];
		for (int k = 0; k < 9; k++) {	/* one thing is wrong in each but the first and the fourth */
			SCNSkinner *s = [SCNSkinner skinnerWithBaseGeometry:k == 1 ? nil : g bones:k == 2 ? @[] : k == 3 ? @[ y, x ] : @[ x, y ] boneInverseBindTransforms:k == 4 ? nil : k == 5 ? @[ inverse[0] ] : inverse
				boneWeights:k == 6 ? (id)nil : k == 8 ? vs : bw boneIndices:k == 7 ? (id)nil : bi];
			printf("%d %s %s %lu %s\n", k, plain(s.description).UTF8String, s.skeleton.name.UTF8String ?: "-", (unsigned long)s.boneInverseBindTransforms.count, plain(s.boneWeights.description).UTF8String);
		}
		SCNSkinner *s = [SCNSkinner skinnerWithBaseGeometry:g bones:@[ x, y ] boneInverseBindTransforms:inverse boneWeights:bw boneIndices:bi]; m4("", s.baseGeometryBindTransform); m4("", s.boneInverseBindTransforms[1].SCNMatrix4Value);
		SCNNode *n = [SCNNode node]; n.skinner = s; printf(" %d %d %d\n", n.geometry == nil, [n clone].skinner == s, s.baseGeometry == g);
		s.baseGeometryBindTransform = SCNMatrix4MakeScale(2, 2, 2); s.skeleton = y; showArchive(s); s = again(s); printf("%lu %s", (unsigned long)s.bones.count, s.bones[1].name.UTF8String); s.skeleton = nil; printf(" %d", s.skeleton == nil);
	});
	section("flattened", ^{
		SCNNode *f = [SCNNode node], *a = [SCNNode nodeWithGeometry:[SCNBox boxWithWidth:1 height:1 length:1 chamferRadius:0]], *b = [SCNNode nodeWithGeometry:[SCNSphere sphereWithRadius:1]], *c = [SCNNode nodeWithGeometry:a.geometry];
		f.name = @"f"; f.position = SCNVector3Make(0, 0, 7); a.position = SCNVector3Make(3, 0, 0); b.scale = SCNVector3Make(2, 1, 1); c.position = SCNVector3Make(0, 5, 0); [f addChildNode:a]; [f addChildNode:b]; [f addChildNode:c];	/* macOS puts a child's child in the wrong place */
		void (^flat)(void) = ^{
			SCNNode *q = [f flattenedClone]; [SCNTransaction flush]; printf("%s %lu %lu %d", plain(q.description).UTF8String, (unsigned long)q.childNodes.count, (unsigned long)q.geometry.materials.count, q.geometry.firstMaterial == a.geometry.firstMaterial);
			SCNVector3 lo, hi; [q.geometry getBoundingBoxMin:&lo max:&hi]; v3("", q.position); v3("", lo); v3("", hi); puts("");
			for (SCNGeometrySource *s in q.geometry.geometrySources) printf(" %s\n", plain(s.description).UTF8String);
			for (SCNGeometryElement *e in q.geometry.geometryElements) printf(" %s\n", plain(e.description).UTF8String);
		};
		flat(); b.hidden = YES; flat(); a.hidden = YES; flat(); a.hidden = b.hidden = NO; [b removeFromParentNode]; flat(); f.geometry = [SCNBox new]; flat();
	});
	return 0;
}
