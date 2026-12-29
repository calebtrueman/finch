/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * SceneKit's files, damaged ones: none may stop the program, and none may go on without end. Finch's own expected output
 * (macOS never comes back from some of these).
 */
#include "scenekit-print.h"

static NSString *folder;
static NSURL *file(NSString *name) { return [NSURL fileURLWithPath:[folder stringByAppendingPathComponent:name]]; }
static uint64_t seed = 88172645463325252ull;
static uint64_t chance(void) { seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17; return seed; }
static SCNScene *everything(void)
{
	SCNScene *s = [SCNScene scene]; s.background.contents = NSColor.blueColor; [s setAttribute:@{ @"a": @[ @1, @"x" ] } forKey:@"mine"];
	SCNNode *n = [SCNNode nodeWithGeometry:[SCNBox boxWithWidth:1 height:2 length:3 chamferRadius:.1]]; n.name = @"box"; [s.rootNode addChildNode:n];
	SCNVector3 points[4] = { { 0, 0, 0 }, { 1, 0, 0 }, { 0, 1, 0 }, { 0, 0, 1 } }; int corners[12] = { 0, 1, 2, 0, 2, 3, 0, 3, 1, 1, 2, 3 };
	SCNGeometrySource *v = [SCNGeometrySource geometrySourceWithVertices:points count:4]; SCNGeometryElement *e = [SCNGeometryElement geometryElementWithData:[NSData dataWithBytes:corners length:sizeof corners] primitiveType:SCNGeometryPrimitiveTypeTriangles primitiveCount:4 bytesPerIndex:4];
	SCNGeometry *g = [SCNGeometry geometryWithSources:@[ v ] elements:@[ e ]]; g.firstMaterial = [SCNMaterial material]; g.firstMaterial.diffuse.contents = NSColor.redColor; SCNNode *m = [SCNNode nodeWithGeometry:g]; [n addChildNode:m];
	m.morpher = [SCNMorpher new]; m.morpher.targets = @[ g ]; [m.morpher setWeight:.5 forTargetAtIndex:0];
	float weights[4] = { 1, 1, 1, 1 }; short bones[4] = { 0, 0, 0, 0 };
	SCNGeometrySource *w = [SCNGeometrySource geometrySourceWithData:[NSData dataWithBytes:weights length:sizeof weights] semantic:SCNGeometrySourceSemanticBoneWeights vectorCount:4 floatComponents:YES componentsPerVector:1 bytesPerComponent:4 dataOffset:0 dataStride:4];
	SCNGeometrySource *b = [SCNGeometrySource geometrySourceWithData:[NSData dataWithBytes:bones length:sizeof bones] semantic:SCNGeometrySourceSemanticBoneIndices vectorCount:4 floatComponents:NO componentsPerVector:1 bytesPerComponent:2 dataOffset:0 dataStride:2];
	m.skinner = [SCNSkinner skinnerWithBaseGeometry:g bones:@[ n ] boneInverseBindTransforms:@[ [NSValue valueWithSCNMatrix4:SCNMatrix4Identity] ] boneWeights:w boneIndices:b];
	m.light = [SCNLight light]; m.camera = [SCNCamera camera]; m.constraints = @[ [SCNLookAtConstraint lookAtConstraintWithTarget:n] ]; [m runAction:[SCNAction sequence:@[ [SCNAction waitForDuration:1], [SCNAction moveByX:1 y:2 z:3 duration:1] ]] forKey:@"act"];
	CAKeyframeAnimation *k = [CAKeyframeAnimation animationWithKeyPath:@"position.x"]; k.values = @[ @1, @2, @3 ]; k.duration = 1; k.calculationMode = kCAAnimationCubic; CABasicAnimation *o = [CABasicAnimation animationWithKeyPath:@"opacity"]; o.toValue = @0; o.duration = 1;
	CAAnimationGroup *all = [CAAnimationGroup animation]; all.animations = @[ k, o ]; all.duration = 1; [m addAnimation:all forKey:@"all"]; [m addAnimation:k forKey:@"key"]; return s;
}
/* read, and use what came of it */
static BOOL use(NSData *data)
{
	__block BOOL read = NO;
	@autoreleasepool {
		@try {
			SCNScene *s = [[SCNSceneSource sceneSourceWithData:data options:nil] sceneWithOptions:nil error:nil]; read = s != nil;
			[s.rootNode enumerateHierarchyUsingBlock:^(SCNNode *n, BOOL *stop) {
				SCNVector3 lo, hi; [n getBoundingBoxMin:&lo max:&hi]; for (SCNGeometrySource *one in n.geometry.geometrySources) (void)one.data.length; (void)n.worldTransform; (void)[n clone]; (void)n.description;
				for (NSString *key in n.animationKeys) (void)[n animationForKey:key].description;
			}];
		} @catch (NSException *x) { printf("raised %s %s\n", x.name.UTF8String, x.reason.UTF8String); }
	}
	return read;
}
static void spoil(const char *what, NSData *whole)
{
	int read = 0; printf("whole %d", use(whole));
	for (int i = 0; i < 2000; i++) {
		NSMutableData *d = [whole mutableCopy]; int times = 1 + (int)(chance() % 4); while (times--) ((uint8_t *)d.mutableBytes)[chance() % d.length] = chance() % 4 ? (uint8_t)chance() : 0xff;
		if (chance() % 8 == 0) d.length = chance() % d.length; read += use(d);
	}
	printf(" %s: still here, some read %d, some not %d", what, read > 0, read < 2000);
}
int main(void)
{
	setvbuf(stdout, NULL, _IOLBF, 0); freopen("/dev/null", "w", stderr);
	@autoreleasepool {
		folder = [NSTemporaryDirectory() stringByAppendingPathComponent:[@"finch-scenekit-" stringByAppendingString:NSUUID.UUID.UUIDString]];
		if (![NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:NO attributes:nil error:NULL]) { puts("no folder"); return 1; }
	}
	section("archives", ^{
		SCNScene *s = everything(); spoil("bytes changed", [NSKeyedArchiver archivedDataWithRootObject:s requiringSecureCoding:YES error:nil]);
	});
	section("packed ones", ^{
		SCNScene *s = everything(); [s writeToURL:file(@"a.scnz") options:nil delegate:nil progressHandler:nil]; NSData *whole = [NSData dataWithContentsOfURL:file(@"a.scnz")]; printf("whole %d", [SCNScene sceneWithURL:file(@"a.scnz") options:nil error:nil] != nil);
		for (NSData *d in @[ [@"zzzz" dataUsingEncoding:NSUTF8StringEncoding], NSData.data, [whole subdataWithRange:NSMakeRange(0, whole.length / 2)], [NSMutableData dataWithLength:1000] ]) {
			[d writeToURL:file(@"b.scnz") atomically:NO]; NSError *e = nil; SCNScene *r = [SCNScene sceneWithURL:file(@"b.scnz") options:nil error:&e]; printf(" %d %ld", r != nil, (long)e.code);
		}
	});
	section("a file that refers to itself", ^{
		for (NSArray *pair in @[ @[ @"self.scn", @"self.scn" ], @[ @"one.scn", @"two.scn" ], @[ @"two.scn", @"one.scn" ] ]) {
			SCNScene *s = [SCNScene scene]; SCNReferenceNode *r = [SCNReferenceNode referenceNodeWithURL:file(pair[1])]; r.name = @"inner"; [s.rootNode addChildNode:r]; [s writeToURL:file(pair[0]) options:nil delegate:nil progressHandler:nil];
		}
		for (NSString *name in @[ @"self.scn", @"one.scn" ]) { SCNReferenceNode *r = [SCNReferenceNode referenceNodeWithURL:file(name)]; [r load]; __block int depth = 0; [r enumerateHierarchyUsingBlock:^(SCNNode *n, BOOL *stop) { depth++; }]; printf(" %d nodes %d", r.loaded, depth); }
	});
	[NSFileManager.defaultManager removeItemAtPath:folder error:NULL];
	return 0;
}
