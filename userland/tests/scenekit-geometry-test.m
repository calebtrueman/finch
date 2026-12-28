/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * SceneKit's geometries: the shapes' vertices and triangles in their order, sources, elements, bounds and
 * archives. The same on macOS and on Finch.
 */
#include "scenekit-print.h"

static void source(SCNGeometrySource *s)
{
	printf("%s | %ld %d %ld %ld %ld %ld %lu\n", plain(s.description).UTF8String, (long)s.vectorCount, s.floatComponents, (long)s.componentsPerVector,
	       (long)s.bytesPerComponent, (long)s.dataOffset, (long)s.dataStride, (unsigned long)s.data.length);
}
static void element(SCNGeometryElement *e)
{
	printf("%s | %ld %ld %ld %ld %d %ld+%ld %s %s %s %lu\n", plain(e.description).UTF8String, (long)e.primitiveType, (long)e.primitiveCount, (long)e.bytesPerIndex,
	       (long)e.indicesChannelCount, e.interleavedIndicesChannels, e.primitiveRange.location == NSNotFound ? -1 : (long)e.primitiveRange.location,
	       (long)e.primitiveRange.length, number(e.pointSize), number(e.minimumPointScreenSpaceRadius), number(e.maximumPointScreenSpaceRadius), (unsigned long)e.data.length);
}
static void bounds(SCNGeometry *g)
{
	SCNVector3 lo = { 9, 9, 9 }, hi = { 9, 9, 9 }, c = { 9, 9, 9 };
	CGFloat r = 9;
	printf("box %d", [g getBoundingBoxMin:&lo max:&hi]); v3("", lo); v3("", hi);
	if ([g isKindOfClass:SCNFloor.class]) { puts(""); return; }
	printf(" sphere %d", [g getBoundingSphereCenter:&c radius:&r]); v3("", c); printf(" %s\n", number(r));
}
/* All of a small mesh; of a large one the sums, weighted by place, so that the order counts. */
static void mesh(const char *name, SCNGeometry *g, BOOL all)
{
	[SCNTransaction flush];
	printf("-- %s %s\n", name, plain(g.description).UTF8String);
	digits = all ? 4 : 3;
	for (SCNGeometrySource *s in g.geometrySources) {
		source(s);
		const char *bytes = s.data.bytes;
		double sum = 0;
		for (NSInteger i = 0; i < s.vectorCount; i++) {
			const float *f = (const void *)(bytes + s.dataOffset + i * s.dataStride);
			for (NSInteger k = 0; k < s.componentsPerVector; k++) {
				if (all) printf(" %s", number(f[k]));
				sum += f[k] * (double)(i % 97 + 1) * (k + 1);
			}
			if (all && i % 6 == 5) puts("");
		}
		if (all) puts(""); else printf(" sum %s\n", number(sum));
	}
	for (SCNGeometryElement *e in g.geometryElements) {
		element(e);
		const void *bytes = e.data.bytes;
		unsigned long sum = 0;
		for (NSUInteger i = 0; i < e.data.length / (NSUInteger)e.bytesPerIndex; i++) {
			unsigned v = e.bytesPerIndex == 2 ? ((const unsigned short *)bytes)[i] : ((const unsigned *)bytes)[i];
			if (all) printf(" %u%s", v, i % 3 == 2 ? "," : "");
			sum = sum * 31 + v;
		}
		if (all) puts(""); else printf(" sum %lx\n", sum);
	}
	digits = 5;
	bounds(g);
}
#define SHAPE(name, all, class, make, ...) do { class *g = make; __VA_ARGS__; mesh(name, g, all); } while (0)

int main(void)
{
	setvbuf(stdout, NULL, _IOLBF, 0);
	section("planes", ^{
		SHAPE("plane", YES, SCNPlane, [SCNPlane planeWithWidth:2 height:4], );
		SHAPE("cut", YES, SCNPlane, [SCNPlane planeWithWidth:2 height:4], g.widthSegmentCount = 2; g.heightSegmentCount = 3);
		SHAPE("round", YES, SCNPlane, [SCNPlane planeWithWidth:2 height:4], g.cornerRadius = .5; g.cornerSegmentCount = 2; g.widthSegmentCount = 2; g.heightSegmentCount = 3);
		SHAPE("too round", YES, SCNPlane, [SCNPlane planeWithWidth:2 height:4], g.cornerRadius = 5; g.cornerSegmentCount = 1);
		SHAPE("fine", NO, SCNPlane, [SCNPlane planeWithWidth:3 height:2], g.cornerRadius = .3);
	});
	section("boxes", ^{
		SHAPE("box", YES, SCNBox, [SCNBox boxWithWidth:2 height:4 length:6 chamferRadius:0], );
		SHAPE("cut", YES, SCNBox, [SCNBox boxWithWidth:2 height:4 length:6 chamferRadius:0], g.widthSegmentCount = 2; g.lengthSegmentCount = 3);
		SHAPE("round", YES, SCNBox, [SCNBox boxWithWidth:2 height:4 length:6 chamferRadius:.5], g.chamferSegmentCount = 3);
		SHAPE("rounder", NO, SCNBox, [SCNBox boxWithWidth:2 height:4 length:6 chamferRadius:.5], g.widthSegmentCount = 2; g.heightSegmentCount = 3);
		SHAPE("too round", NO, SCNBox, [SCNBox boxWithWidth:2 height:4 length:6 chamferRadius:5], g.chamferSegmentCount = 12);
		SHAPE("one step", NO, SCNBox, [SCNBox boxWithWidth:1 height:1 length:1 chamferRadius:.1], g.chamferSegmentCount = 1);
	});
	section("pyramids", ^{
		SHAPE("pyramid", YES, SCNPyramid, [SCNPyramid pyramidWithWidth:2 height:4 length:6], );
		SHAPE("cut", YES, SCNPyramid, [SCNPyramid pyramidWithWidth:2 height:4 length:6], g.widthSegmentCount = 2; g.heightSegmentCount = 2);
	});
	section("spheres", ^{
		SHAPE("sphere", NO, SCNSphere, [SCNSphere sphereWithRadius:2], );
		SHAPE("coarse", YES, SCNSphere, [SCNSphere sphereWithRadius:2], g.segmentCount = 4);
		SHAPE("one", YES, SCNSphere, [SCNSphere sphereWithRadius:2], g.segmentCount = 1);
		SHAPE("icosahedron", YES, SCNSphere, [SCNSphere sphereWithRadius:2], g.geodesic = YES; g.segmentCount = 6);
		SHAPE("geodesic", YES, SCNSphere, [SCNSphere sphereWithRadius:2], g.geodesic = YES; g.segmentCount = 8);
		for (NSNumber *n in @[ @9, @15, @33, @87 ]) SHAPE("finer", NO, SCNSphere, [SCNSphere sphereWithRadius:2], g.geodesic = YES; g.segmentCount = n.integerValue);
	});
	section("cylinders, cones and tubes", ^{
		SHAPE("cylinder", NO, SCNCylinder, [SCNCylinder cylinderWithRadius:1 height:2], );
		SHAPE("coarse", YES, SCNCylinder, [SCNCylinder cylinderWithRadius:1 height:2], g.radialSegmentCount = 5; g.heightSegmentCount = 2);
		SHAPE("cone", NO, SCNCone, [SCNCone coneWithTopRadius:.5 bottomRadius:1 height:2], );
		SHAPE("tip", YES, SCNCone, [SCNCone coneWithTopRadius:0 bottomRadius:1 height:2], g.radialSegmentCount = 5; g.heightSegmentCount = 2);
		SHAPE("on its tip", YES, SCNCone, [SCNCone coneWithTopRadius:1 bottomRadius:0 height:2], g.radialSegmentCount = 5; g.heightSegmentCount = 2);
		SHAPE("tube", NO, SCNTube, [SCNTube tubeWithInnerRadius:.4 outerRadius:1 height:2], );
		SHAPE("coarse", YES, SCNTube, [SCNTube tubeWithInnerRadius:.25 outerRadius:1 height:2], g.radialSegmentCount = 3; g.heightSegmentCount = 2);
		SHAPE("inside out", YES, SCNTube, [SCNTube tubeWithInnerRadius:2 outerRadius:1 height:2], );
	});
	section("capsules, tori and floors", ^{
		SHAPE("capsule", NO, SCNCapsule, [SCNCapsule capsuleWithCapRadius:1 height:5], );
		SHAPE("coarse", YES, SCNCapsule, [SCNCapsule capsuleWithCapRadius:1 height:10], g.radialSegmentCount = 3; g.capSegmentCount = 2; g.heightSegmentCount = 2);
		SHAPE("short", YES, SCNCapsule, [SCNCapsule capsuleWithCapRadius:1 height:1], g.radialSegmentCount = 3; g.capSegmentCount = 2);
		SHAPE("torus", NO, SCNTorus, [SCNTorus torusWithRingRadius:2 pipeRadius:.5], );
		SHAPE("coarse", YES, SCNTorus, [SCNTorus torusWithRingRadius:2 pipeRadius:.5], g.ringSegmentCount = 4; g.pipeSegmentCount = 3);
		SHAPE("floor", NO, SCNFloor, [SCNFloor floor], );
		SHAPE("small floor", YES, SCNFloor, [SCNFloor floor], g.width = 10; g.length = 4; g.name = @"f");
	});
	section("defaults", ^{
		SCNFloor *f = [SCNFloor floor];
		printf("%s %s %s %d %s %s %s", number(f.reflectivity), number(f.reflectionFalloffStart), number(f.reflectionFalloffEnd), f.reflectionCategoryBitMask == NSUIntegerMax,
		       number(f.width), number(f.length), number(f.reflectionResolutionScaleFactor));
		SCNBox *b = [SCNBox boxWithWidth:.1 height:-2 length:0 chamferRadius:-1]; b.widthSegmentCount = -3;
		printf(" %.17g %s %s %s %ld", b.width, number(b.height), number(b.length), number(b.chamferRadius), (long)b.widthSegmentCount);
	});
	static SCNVector3 v[] = { { 0, 0, 0 }, { 1, 0, 0 }, { 0, 2, 0 }, { 0, 0, 3 } };
	static CGPoint t[] = { { 0, 0 }, { 1, .5 }, { 0, 1 }, { .2, .3 } };
	static short order[] = { 0, 1, 2, 0, 2, 3 };
	NSData *indices = [NSData dataWithBytes:order length:sizeof order], *twelve = [NSMutableData dataWithLength:48];
	section("sources", ^{
		source([SCNGeometrySource geometrySourceWithVertices:v count:4]); source([SCNGeometrySource geometrySourceWithNormals:v count:4]);
		source([SCNGeometrySource geometrySourceWithTextureCoordinates:t count:4]); source([SCNGeometrySource geometrySourceWithVertices:NULL count:0]);
		source([SCNGeometrySource geometrySourceWithData:twelve semantic:SCNGeometrySourceSemanticColor vectorCount:3 floatComponents:YES componentsPerVector:4 bytesPerComponent:4 dataOffset:0 dataStride:16]);
		source([SCNGeometrySource geometrySourceWithData:twelve semantic:SCNGeometrySourceSemanticBoneIndices vectorCount:6 floatComponents:NO componentsPerVector:4 bytesPerComponent:2 dataOffset:0 dataStride:0]);
		source([SCNGeometrySource geometrySourceWithData:twelve semantic:SCNGeometrySourceSemanticVertex vectorCount:30 floatComponents:YES componentsPerVector:3 bytesPerComponent:4 dataOffset:0 dataStride:0]);
		source([SCNGeometrySource geometrySourceWithData:nil semantic:SCNGeometrySourceSemanticVertex vectorCount:3 floatComponents:YES componentsPerVector:3 bytesPerComponent:4 dataOffset:0 dataStride:12]);
		showArchive([SCNGeometrySource geometrySourceWithVertices:v count:4]); source(again([SCNGeometrySource geometrySourceWithTextureCoordinates:t count:4]));
		printf("%s %s %s %s %s %s %s %s %s", SCNGeometrySourceSemanticVertex.UTF8String, SCNGeometrySourceSemanticNormal.UTF8String, SCNGeometrySourceSemanticColor.UTF8String,
		       SCNGeometrySourceSemanticTexcoord.UTF8String, SCNGeometrySourceSemanticTangent.UTF8String, SCNGeometrySourceSemanticVertexCrease.UTF8String,
		       SCNGeometrySourceSemanticEdgeCrease.UTF8String, SCNGeometrySourceSemanticBoneWeights.UTF8String, SCNGeometrySourceSemanticBoneIndices.UTF8String);
	});
	section("elements", ^{
		SCNGeometryElement *e = [SCNGeometryElement geometryElementWithData:indices primitiveType:SCNGeometryPrimitiveTypeTriangles primitiveCount:2 bytesPerIndex:2];
		element(e); e.primitiveRange = NSMakeRange(1, 1); e.pointSize = 4; element(e); showArchive(e); { SCNGeometryElement *a = again(e); printf("%ld %lu\n", (long)a.primitiveCount, (unsigned long)a.primitiveRange.location); }
		for (int kind = 0; kind < 5; kind++) element([SCNGeometryElement geometryElementWithData:indices primitiveType:kind primitiveCount:2 bytesPerIndex:2]);
		element([SCNGeometryElement geometryElementWithData:nil primitiveType:SCNGeometryPrimitiveTypeTriangles primitiveCount:2 bytesPerIndex:2]);
		element([SCNGeometryElement geometryElementWithData:indices primitiveType:SCNGeometryPrimitiveTypeTriangles primitiveCount:1 indicesChannelCount:2 interleavedIndicesChannels:NO bytesPerIndex:2]);
	});
	section("geometries of one's own", ^{
		SCNGeometrySource *s = [SCNGeometrySource geometrySourceWithVertices:v count:4], *n = [SCNGeometrySource geometrySourceWithNormals:v count:4], *uv = [SCNGeometrySource geometrySourceWithTextureCoordinates:t count:4];
		SCNGeometryElement *e = [SCNGeometryElement geometryElementWithData:indices primitiveType:SCNGeometryPrimitiveTypeTriangles primitiveCount:2 bytesPerIndex:2];
		SCNGeometry *g = [SCNGeometry geometryWithSources:@[ uv, n, s ] elements:@[ e ]];
		printf("%s %lu %d %d %d %d %lu %d %d %d\n", plain(g.description).UTF8String, (unsigned long)g.materials.count, g.geometryElements[0] == e, g.geometrySourceChannels == nil,
		       g.levelsOfDetail == nil, g.tessellator == nil, (unsigned long)g.subdivisionLevel, g.wantsAdaptiveSubdivision, g.edgeCreasesElement == nil, g.edgeCreasesSource == nil);
		for (SCNGeometrySource *each in g.geometrySources) source(each);
		bounds(g);
		printf("%lu %lu", (unsigned long)[g geometrySourcesForSemantic:SCNGeometrySourceSemanticNormal].count, (unsigned long)[g geometrySourcesForSemantic:@"x"].count);
		@try { [g geometryElementAtIndex:5]; } @catch (NSException *x) { printf(" %s", x.name.UTF8String); }
		SCNGeometry *c = [g copy];
		printf(" %d %d %d\n", c.geometrySources[0] == g.geometrySources[0], c.geometryElements[0] == e, c.firstMaterial == g.firstMaterial);
		g.materials = @[]; g.name = @"g"; g.levelsOfDetail = @[ [SCNLevelOfDetail levelOfDetailWithGeometry:nil screenSpaceRadius:3] ]; g.tessellator = [SCNGeometryTessellator new]; g.subdivisionLevel = 2;
		SCNVector3 lo = { 0, 0, 0 }, hi = { 9, 8, 7 }; [g setBoundingBoxMin:&lo max:&hi]; bounds(g); [g setValue:@4 forKey:@"custom"];
		showArchive(g); g = again(g); bounds(g); printf("%lu %lu %s %lu %lu %s", (unsigned long)g.geometrySources.count, (unsigned long)g.geometryElements.count, g.name.UTF8String, (unsigned long)g.levelsOfDetail.count,
		       (unsigned long)g.subdivisionLevel, [[g valueForKey:@"custom"] description].UTF8String);
	});
	section("empty ones", ^{
		SCNGeometry *g = [SCNGeometry geometry]; bounds(g); printf("%s %lu %lu", plain(g.description).UTF8String, (unsigned long)g.materials.count, (unsigned long)g.geometrySources.count);
		g = [SCNGeometry geometryWithSources:@[] elements:nil]; printf(" %lu %lu", (unsigned long)g.materials.count, (unsigned long)g.geometryElements.count);
		SCNBox *b = [SCNBox new]; printf(" %lu %d", (unsigned long)b.materials.count, b.firstMaterial != nil);
	});
	section("levels and tessellation", ^{
		SCNLevelOfDetail *near = [SCNLevelOfDetail levelOfDetailWithGeometry:nil screenSpaceRadius:5], *far = [SCNLevelOfDetail levelOfDetailWithGeometry:[SCNGeometry geometry] worldSpaceDistance:7];
		printf("%s %s %s | %s %s %s\n", plain(near.description).UTF8String, number(near.screenSpaceRadius), number(near.worldSpaceDistance), plain(far.description).UTF8String, number(far.screenSpaceRadius), number(far.worldSpaceDistance));
		showArchive(near); showArchive(far); near = again(near); printf("%s\n", number(near.screenSpaceRadius));
		SCNGeometryTessellator *z = [SCNGeometryTessellator new]; showArchive(z); z.adaptive = YES; z.edgeTessellationFactor = 3; z.smoothingMode = SCNTessellationSmoothingModePhong; showArchive(again(z)); showArchive([z copy]);
	});
	section("shapes in archives", ^{
		for (Class shape in @[ SCNPlane.class, SCNBox.class, SCNPyramid.class, SCNSphere.class, SCNCylinder.class, SCNCone.class, SCNTube.class, SCNCapsule.class, SCNTorus.class, SCNFloor.class ]) {
			SCNGeometry *g = [shape new];
			g.materials = @[]; g.name = @"n";
			showArchive(g);
		}
		SCNBox *b = [SCNBox boxWithWidth:2 height:3 length:4 chamferRadius:.5]; b.materials = @[]; b.chamferSegmentCount = 4; b.widthSegmentCount = 7;
		showArchive([b copy]); b = again(b); printf("%s %ld %ld %s\n", number(b.width), (long)b.chamferSegmentCount, (long)b.widthSegmentCount, number(b.chamferRadius));
	});
	return 0;
}
