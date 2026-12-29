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
	section("COLLADA files", ^{
		SCNScene *s = everything(); [s writeToURL:file(@"a.dae") options:nil delegate:nil progressHandler:nil]; NSData *whole = [NSData dataWithContentsOfURL:file(@"a.dae")]; spoil("bytes changed", whole);
		int read = 0;
		for (int i = 0; i < 2000; i++) {        /* still XML, with other numbers and names */
			NSMutableData *d = [whole mutableCopy]; char *p = d.mutableBytes;
			for (int k = 0; k < 1 + i % 20; k++) for (;;) { NSUInteger at = chance() % d.length; if (isdigit(p[at])) { p[at] = "0123456789-.e "[chance() % 14]; break; } }
			read += use(d);
		}
		printf("; numbers changed: still here, some read %d", read > 0);
	});
	section("COLLADA files made to do harm", ^{
#define DAE(body) @"<COLLADA xmlns=\"http://www.collada.org/2005/11/COLLADASchema\" version=\"1.4.1\">" body @"<scene><instance_visual_scene url=\"#v\"/></scene></COLLADA>"
		[@"secret" writeToURL:file(@"secret.txt") atomically:NO encoding:NSUTF8StringEncoding error:nil];
		NSMutableString *twice = [NSMutableString string]; for (int i = 1; i < 64; i++) [twice appendFormat:@"<node id=\"n%d\"><instance_node url=\"#n%d\"/><instance_node url=\"#n%d\"/></node>", i, i - 1, i - 1];
		NSMutableString *deep = [NSMutableString string]; for (int i = 0; i < 1500; i++) [deep appendString:@"<node>"]; for (int i = 0; i < 1500; i++) [deep appendString:@"</node>"];
		NSMutableString *deeper = [NSMutableString string]; for (int i = 0; i < 500000; i++) [deeper appendString:@"<node>"];
		NSString *mesh = DAE(@"<library_geometries><geometry id=\"g\"><mesh><source id=\"p\"><float_array id=\"a\" count=\"9\">0 0 0 1 0 0 0 1 0</float_array><technique_common><accessor source=\"#a\" %@><param name=\"X\" type=\"float\"/><param name=\"Y\" type=\"float\"/><param name=\"Z\" type=\"float\"/></accessor></technique_common></source><vertices id=\"t\"><input semantic=\"POSITION\" source=\"#p\"/></vertices>%@</mesh></geometry></library_geometries><library_visual_scenes><visual_scene id=\"v\"><node><instance_geometry url=\"#g\"/></node></visual_scene></library_visual_scenes>");
		NSArray *all = @[
			@[ @"entities that grow", @"<!DOCTYPE COLLADA [<!ENTITY a \"aaaaaaaaaa\"><!ENTITY b \"&a;&a;&a;&a;&a;&a;&a;&a;&a;&a;\"><!ENTITY c \"&b;&b;&b;&b;&b;&b;&b;&b;&b;&b;\">]>" DAE(@"<library_visual_scenes><visual_scene id=\"v\"><node name=\"&c;\"/></visual_scene></library_visual_scenes>") ],
			@[ @"another file as an entity", [NSString stringWithFormat:@"<!DOCTYPE COLLADA [<!ENTITY x SYSTEM \"%@\">]>" DAE(@"<library_visual_scenes><visual_scene id=\"v\"><node>&x;</node></visual_scene></library_visual_scenes>"), file(@"secret.txt").absoluteString] ],
			@[ @"a node in itself", DAE(@"<library_nodes><node id=\"a\"><instance_node url=\"#b\"/></node><node id=\"b\"><instance_node url=\"#a\"/></node></library_nodes><library_visual_scenes><visual_scene id=\"v\"><node id=\"c\"><instance_node url=\"#a\"/><instance_node url=\"#c\"/></node></visual_scene></library_visual_scenes>") ],
			@[ @"doubled 64 times", [NSString stringWithFormat:DAE(@"<library_nodes><node id=\"n0\"/>%@</library_nodes><library_visual_scenes><visual_scene id=\"v\"><node><instance_node url=\"#n63\"/></node></visual_scene></library_visual_scenes>"), twice] ],
			@[ @"1500 deep", [NSString stringWithFormat:DAE(@"<library_visual_scenes><visual_scene id=\"v\">%@</visual_scene></library_visual_scenes>"), deep] ], @[ @"500000 deep", [NSString stringWithFormat:DAE(@"<library_visual_scenes><visual_scene id=\"v\">%@</visual_scene></library_visual_scenes>"), deeper] ],
			@[ @"a controller of itself", DAE(@"<library_controllers><controller id=\"k\"><skin source=\"#k\"/></controller></library_controllers><library_visual_scenes><visual_scene id=\"v\"><node><instance_controller url=\"#k\"/></node></visual_scene></library_visual_scenes>") ] ];
		for (NSArray *one in all) {
			SCNScene *r = [[SCNSceneSource sceneSourceWithData:[one[1] dataUsingEncoding:NSUTF8StringEncoding] options:nil] sceneWithOptions:nil error:nil]; __block int count = 0, named = 0; [r.rootNode enumerateHierarchyUsingBlock:^(SCNNode *n, BOOL *stop) { count++; named += n.name.length > 0; }];
			printf(" %s: %d, %d nodes, %d names\n", [one[0] UTF8String], r != nil, count, named);
		}
#define INPUT @"<input semantic=\"VERTEX\" source=\"#t\" offset=\"0\"/>"
		for (NSArray *one in @[ @[ @"count=\"3\" stride=\"3\"", @"<triangles count=\"1\">" INPUT @"<p>0 1 2</p></triangles>" ], @[ @"count=\"3\" stride=\"3\"", @"<triangles count=\"1\">" INPUT @"<p>0 1 3</p></triangles>" ], @[ @"count=\"3\" stride=\"3\"", @"<triangles count=\"1\">" INPUT @"<p>0 1 -1</p></triangles>" ],
			@[ @"count=\"3\" stride=\"3\"", @"<triangles count=\"1\">" INPUT @"<p>0 1 99999999999999999999</p></triangles>" ], @[ @"count=\"4000000000\" stride=\"3\"", @"<triangles count=\"1\">" INPUT @"<p>0 1 2</p></triangles>" ], @[ @"count=\"3\" stride=\"-3\"", @"<triangles count=\"1\">" INPUT @"<p>0 1 2</p></triangles>" ],
			@[ @"count=\"3\" stride=\"9223372036854775807\"", @"<triangles count=\"1\">" INPUT @"<p>0 1 2</p></triangles>" ], @[ @"count=\"3\" stride=\"3\" offset=\"8\"", @"<triangles count=\"1\">" INPUT @"<p>0 1 2</p></triangles>" ], @[ @"count=\"3\" stride=\"3\" offset=\"-9\"", @"<triangles count=\"1\">" INPUT @"<p>0 1 2</p></triangles>" ],
			@[ @"count=\"3\" stride=\"3\"", @"<polylist count=\"1\">" INPUT @"<vcount>400000000</vcount><p>0 1 2</p></polylist>" ], @[ @"count=\"3\" stride=\"3\"", @"<polylist count=\"1\">" INPUT @"<vcount>-3 6</vcount><p>0 1 2</p></polylist>" ], @[ @"count=\"3\" stride=\"3\"", @"<triangles count=\"1\"><input semantic=\"VERTEX\" source=\"#t\" offset=\"4000000000\"/><p>0 1 2</p></triangles>" ] ]) {
			SCNScene *r = [[SCNSceneSource sceneSourceWithData:[[NSString stringWithFormat:mesh, one[0], one[1]] dataUsingEncoding:NSUTF8StringEncoding] options:nil] sceneWithOptions:nil error:nil]; SCNGeometry *g = r.rootNode.childNodes.firstObject.geometry; printf(" (%d %ld %ld)", r != nil, (long)g.geometrySources.firstObject.vectorCount, (long)g.geometryElementCount);
		}
	});
	section("what COLLADA keeps of an animation", ^{
		SCNScene *s = [SCNScene scene]; SCNNode *a = [SCNNode node], *b = [SCNNode node]; a.name = @"a"; b.name = @"b"; [s.rootNode addChildNode:a]; [a addChildNode:b];
		CABasicAnimation *x = [CABasicAnimation animationWithKeyPath:@"position.x"]; x.fromValue = @0; x.toValue = @2; x.duration = 2; [a addAnimation:x forKey:@"slide"]; CABasicAnimation *t = [CABasicAnimation animationWithKeyPath:@"/b.eulerAngles.y"]; t.fromValue = @0; t.toValue = @1; t.duration = .1; [a addAnimation:t forKey:@"turn"];
		CABasicAnimation *o = [CABasicAnimation animationWithKeyPath:@"opacity"]; o.toValue = @0; o.duration = 1; [b addAnimation:o forKey:@"fade"]; [s writeToURL:file(@"m.dae") options:nil delegate:nil progressHandler:nil];
		SCNScene *r = [SCNScene sceneWithURL:file(@"m.dae") options:nil error:nil];
		[r.rootNode enumerateHierarchyUsingBlock:^(SCNNode *n, BOOL *stop) { for (NSString *key in n.animationKeys) for (CAKeyframeAnimation *k in ((CAAnimationGroup *)[n animationForKey:key]).animations) printf(" %s %s %s %s x%lu", n.name.UTF8String, key.UTF8String, k.keyPath.UTF8String, number(k.duration), k.values.count); }];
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
