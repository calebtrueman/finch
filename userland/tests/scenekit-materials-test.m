/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* SceneKit's materials, programs, lights and cameras: values, copies, projections and archives. The same on macOS and on Finch. */
#include "scenekit-print.h"

#define TRY(...) @try { __VA_ARGS__; } @catch (NSException *x) { printf(" %s", x.name.UTF8String); }
static void property(const char *name, SCNMaterialProperty *p)
{
	digits = 3;
	printf("%s:", name); rgb(p.contents);
	printf(" %s | %ld %ld %ld | %ld %ld | %ld %ld %d", number(p.intensity), (long)p.minificationFilter, (long)p.magnificationFilter, (long)p.mipFilter, (long)p.wrapS, (long)p.wrapT,
	       (long)p.mappingChannel, (long)p.textureComponents, p.maxAnisotropy == FLT_MAX);
	if (!SCNMatrix4IsIdentity(p.contentsTransform)) m4("", p.contentsTransform);
	puts("");
	digits = 5;
}
static NSArray<NSString *> *names(void)
{
	return @[ @"diffuse", @"ambient", @"specular", @"emission", @"transparent", @"reflective", @"multiply", @"normal", @"displacement", @"ambientOcclusion", @"selfIllumination", @"metalness",
		@"roughness", @"clearCoat", @"clearCoatRoughness", @"clearCoatNormal" ];
}
/* Which properties a description lists; how a color is written is AppKit's. */
static void described(SCNMaterial *m)
{
	NSArray *lines = [plain(m.description) componentsSeparatedByString:@"\n"];
	for (NSString *line in lines) printf("%s%s", [line componentsSeparatedByString:@" | "][0].UTF8String, line == lines.lastObject ? " " : "\n");
}
static void material(SCNMaterial *m)
{
	described(m);
	printf("%s %s %s %d %d %ld %ld %ld %d %d %ld %d %s %ld\n", number(m.shininess), number(m.transparency), m.lightingModelName.UTF8String, m.litPerPixel, m.doubleSided,
	       (long)m.fillMode, (long)m.cullMode, (long)m.transparencyMode, m.locksAmbientWithDiffuse, m.writesToDepthBuffer, (long)m.colorBufferWriteMask, m.readsFromDepthBuffer, number(m.fresnelExponent), (long)m.blendMode);
	for (NSString *name in names()) property(name.UTF8String, [m valueForKey:name]);
}
static void light(SCNLight *l)
{
	printf("%s", plain(l.description).UTF8String); rgb(l.color); rgb(l.shadowColor);
	printf(" %s %s %d %s %sx%s %lu %ld %s %d %s %d %d %lu %s\n", number(l.temperature), number(l.intensity), l.castsShadow, number(l.shadowRadius), number(l.shadowMapSize.width), number(l.shadowMapSize.height),
	       (unsigned long)l.shadowSampleCount, (long)l.shadowMode, number(l.shadowBias), l.automaticallyAdjustsShadowProjection, number(l.maximumShadowDistance), l.forcesBackFaceCasters,
	       l.sampleDistributedShadowMaps, (unsigned long)l.shadowCascadeCount, number(l.shadowCascadeSplittingFactor));
	printf(" %s %s %s | %s %s %s | %s %s | %d %s\n", number(l.orthographicScale), number(l.zNear), number(l.zFar), number(l.attenuationStartDistance), number(l.attenuationEndDistance),
	       number(l.attenuationFalloffExponent), number(l.spotInnerAngle), number(l.spotOuterAngle), l.categoryBitMask == NSUIntegerMax, l.IESProfileURL.description.UTF8String);
}
static void camera(const char *name, SCNCamera *k)
{
	printf("%s: %s %s %s %ld", name, number(k.fieldOfView), number(k.focalLength), number(k.sensorHeight), (long)k.projectionDirection);
	m4("", k.projectionTransform); m4("", [k projectionTransformWithViewportSize:CGSizeMake(200, 100)]); m4("", [k projectionTransformWithViewportSize:CGSizeMake(100, 200)]); puts("");
}

int main(void)
{
	setvbuf(stdout, NULL, _IOLBF, 0);
	section("a new material", ^{ SCNMaterial *m = [SCNMaterial material]; material(m); showArchive(m); printf("%d %d", m.diffuse == m.diffuse, m.name == nil); });
	section("a material", ^{
		SCNMaterial *m = [SCNMaterial new]; for (NSString *name in names()) (void)[m valueForKey:name];
		m.name = @"n"; m.diffuse.contents = NSColor.redColor; m.lightingModelName = SCNLightingModelPhysicallyBased; m.metalness.contents = @.5; m.diffuse.wrapS = SCNWrapModeMirror;
		m.diffuse.contentsTransform = SCNMatrix4MakeScale(2, 2, 1); m.diffuse.textureComponents = SCNColorMaskRed; m.specular.mappingChannel = 1; m.emission.contents = @"/tmp/none.png"; m.multiply.contents = [NSURL fileURLWithPath:@"/tmp/none.png"];
		NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:2 pixelsHigh:2 bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:8 bitsPerPixel:32];
		NSImage *image = [[NSImage alloc] initWithSize:NSMakeSize(2, 2)]; [image addRepresentation:rep]; m.transparent.contents = (__bridge id)NSColor.blueColor.CGColor; m.reflective.intensity = .25;
		m.shaderModifiers = @{ SCNShaderModifierEntryPointSurface: @"_surface.diffuse = float4(1);" }; m.shininess = 5; m.transparency = .25; m.transparencyMode = SCNTransparencyModeDualLayer; m.fillMode = SCNFillModeLines;
		m.blendMode = SCNBlendModeAdd; m.cullMode = SCNCullModeFront; m.doubleSided = YES; m.writesToDepthBuffer = NO;
		material(m); showArchive(m); material([m copy]); SCNMaterial *back = again(m); material(back); printf("%s\n", back.shaderModifiers.description.UTF8String);
		m.normal.contents = image; back = [m copy]; printf("%d %d %d", back.normal.contents == image, back.normal == m.normal, back.shaderModifiers.count == 1); back = again(m); printf(" %d", [back.normal.contents isKindOfClass:NSData.class]);
		m.lightingModelName = @"zz"; printf(" %s", m.lightingModelName.UTF8String); m.lightingModelName = nil; printf(" %d", m.lightingModelName == nil);
		[m setValue:@5 forKey:@"custom"]; printf(" %s %d", [[m valueForKey:@"custom"] description].UTF8String, [m valueForKey:@"none"] == nil); m = again(m); printf(" %s", [[m valueForKey:@"custom"] description].UTF8String);
	});
	section("what is described", ^{
		SCNMaterial *m = [SCNMaterial material]; for (NSString *name in names()) { SCNMaterialProperty *p = [m valueForKey:name]; p.contents = @"x"; } described(m); for (NSString *name in names()) [[m valueForKey:name] setContents:nil]; described(m);
	});
	section("a program or modifiers", ^{
		SCNProgram *p = [SCNProgram program]; NSDictionary *all = @{ SCNShaderModifierEntryPointGeometry: @"x" };
		for (id<SCNShadable> o in @[ [SCNMaterial new], [SCNGeometry geometry] ]) { o.program = p; o.shaderModifiers = all; printf(" %d %d", o.program == p, o.shaderModifiers == nil); o.program = nil; o.shaderModifiers = all; o.program = p; printf(" %d %lu", o.program == nil, (unsigned long)o.shaderModifiers.count); }
	});
	section("properties of one's own", ^{
		property("green", [SCNMaterialProperty materialPropertyWithContents:NSColor.greenColor]); property("nothing", [SCNMaterialProperty materialPropertyWithContents:nil]); property("path", again([SCNMaterialProperty materialPropertyWithContents:@"a.png"]));
	});
	section("names", ^{
		for (NSString *s in @[ SCNLightingModelPhong, SCNLightingModelBlinn, SCNLightingModelLambert, SCNLightingModelConstant, SCNLightingModelPhysicallyBased, SCNLightingModelShadowOnly, SCNShaderModifierEntryPointGeometry,
			SCNShaderModifierEntryPointSurface, SCNShaderModifierEntryPointLightingModel, SCNShaderModifierEntryPointFragment, SCNProgramMappingChannelKey, SCNLightTypeAmbient, SCNLightTypeOmni,
			SCNLightTypeDirectional, SCNLightTypeSpot, SCNLightTypeIES, SCNLightTypeProbe, SCNLightTypeArea ]) printf(" %s", s.UTF8String);
	});
	section("programs", ^{
		SCNProgram *p = [SCNProgram program]; printf("%s %d %d %d %d", plain(p.description).UTF8String, p.opaque, p.library == nil, p.vertexShader == nil, p.delegate == nil); p.vertexFunctionName = @"v"; p.fragmentFunctionName = @"f";
		[p setSemantic:SCNGeometrySourceSemanticVertex forSymbol:@"pos" options:@{ SCNProgramMappingChannelKey: @0 }]; printf(" %s %d\n", [p semanticForSymbol:@"pos"].UTF8String, [p semanticForSymbol:@"x"] == nil);
		showArchive(p); p = again(p); printf("%s %s", p.vertexFunctionName.UTF8String, [p semanticForSymbol:@"pos"].UTF8String); p = [p copy]; printf(" %s %s", p.vertexFunctionName.UTF8String, [p semanticForSymbol:@"pos"].UTF8String);
		SCNMaterial *m = [SCNMaterial material]; m.program = p; printf(" %d %d\n", m.program == p, ((SCNMaterial *)[m copy]).program == p);
		SCNGeometry *g = [SCNGeometry geometry]; printf("%d", g.program == nil); g.program = p; g.shaderModifiers = @{ SCNShaderModifierEntryPointGeometry: @"x" }; printf(" %d %lu %d", g.program == p, (unsigned long)g.shaderModifiers.count, ((SCNGeometry *)[g copy]).program == p);
		g = again(g); printf(" %s %lu", g.program.vertexFunctionName.UTF8String, (unsigned long)g.shaderModifiers.count);
	});
	section("lights", ^{
		SCNLight *l = [SCNLight light]; showArchive(l); light(l);
		printf("%ld %ld (%g %g %g) (%g %g %g) %d (%g %g %g) (%g %g %g) %ld (%g %g %g) %d %d %d\n", (long)l.probeType, (long)l.probeUpdateType, l.probeExtents.x, l.probeExtents.y, l.probeExtents.z, l.probeOffset.x, l.probeOffset.y,
		       l.probeOffset.z, l.parallaxCorrectionEnabled, l.parallaxExtentsFactor.x, l.parallaxExtentsFactor.y, l.parallaxExtentsFactor.z, l.parallaxCenterOffset.x, l.parallaxCenterOffset.y, l.parallaxCenterOffset.z,
		       (long)l.areaType, l.areaExtents.x, l.areaExtents.y, l.areaExtents.z, l.areaPolygonVertices == nil, l.drawsArea, l.doubleSided);
		l = [SCNLight light];	/* on macOS a light whose values were read archives other ones, and reads old ones */
		l.name = @"L"; l.type = SCNLightTypeSpot; l.shadowSampleCount = 4; l.shadowMapSize = CGSizeMake(512, 256); l.color = NSColor.redColor; l.temperature = 3000; l.shadowMode = SCNShadowModeDeferred; l.castsShadow = YES;
		l.shadowColor = [NSColor colorWithSRGBRed:0 green:0 blue:1 alpha:.5]; l.IESProfileURL = [NSURL fileURLWithPath:@"/tmp/none.ies"]; l.spotInnerAngle = 10; l.attenuationEndDistance = 20; l.categoryBitMask = 6;
		showArchive(l); light([l copy]); light(again(l)); l.shadowMode = SCNShadowModeModulated; l = again(l); printf("%ld\n", (long)l.shadowMode);
		property("gobo", l.gobo); property("environment", l.probeEnvironment); l.gobo.contents = @"g.png"; property("gobo", ((SCNLight *)[l copy]).gobo); property("gobo", ((SCNLight *)again(l)).gobo);
		l = [SCNLight light]; l.type = SCNLightTypeProbe; showArchive(l); printf("%lu", (unsigned long)l.sphericalHarmonicsCoefficients.length); /* (asking for these changes other values on macOS) */ TRY([l setValue:@4 forKey:@"custom"]);
	});
	section("cameras", ^{
		SCNCamera *k = [SCNCamera camera]; printf("%s %d %s %s %ld %d\n", plain(k.description).UTF8String, k.wantsDepthOfField, number(k.focusDistance), number(k.fStop), (long)k.apertureBladeCount, k.categoryBitMask == NSUIntegerMax);
		showArchive(k); camera("new", k); property("grading", k.colorGrading); k.focalLength = 50; camera("focal length", k); k.sensorHeight = 36; camera("sensor", k); showArchive(k); camera("again", again(k)); k.fieldOfView = 40; camera("angle", k); k.sensorHeight = 24; camera("sensor", k);
		k.projectionDirection = SCNCameraProjectionDirectionHorizontal; camera("across", k); k.usesOrthographicProjection = YES; k.orthographicScale = 3; k.zNear = 2; k.zFar = 12; camera("parallel", k); k.projectionDirection = SCNCameraProjectionDirectionVertical; camera("parallel", k);
		k.projectionTransform = SCNMatrix4MakeScale(1, 2, 3); camera("own", k); showArchive(k); camera("again", again(k)); camera("copy", [k copy]); k.zNear = 5; camera("not own", k);
		k.name = @"K"; k.wantsDepthOfField = YES; k.colorGrading.contents = @"/tmp/none.cube"; k.automaticallyAdjustsZRange = YES; k.wantsHDR = YES; k.bloomIterationCount = 3; k.contrast = .5; showArchive(k); k = [k copy]; showArchive(k); printf("%s", plain(k.description).UTF8String);
	});
	section("a camera's angles by their old names", ^{
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
		SCNCamera *k = [SCNCamera camera]; void (^say)(SCNCamera *) = ^(SCNCamera *c) { printf(" (%s %s %s %ld)", number(c.xFov), number(c.yFov), number(c.fieldOfView), (long)c.projectionDirection); };
		say(k); k.xFov = 40; say(k); k.yFov = 30; say(k); k.xFov = 0; say(k); k.yFov = 0; say(k); k.xFov = 50; say(k); k.fieldOfView = 20; say(k); k.yFov = 70; say(k); k.focalLength = 50; say(k); say([k copy]);
#pragma clang diagnostic pop
	});
	return 0;
}
