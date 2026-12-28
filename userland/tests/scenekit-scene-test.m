/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* SceneKit's scenes: their values, attributes and archives. The same on macOS and on Finch. */
#include "scenekit-print.h"

static void scene(SCNScene *s)
{
	printf("fog %s %s %s", number(s.fogStartDistance), number(s.fogEndDistance), number(s.fogDensityExponent)); rgb(s.fogColor);
	printf(" reflection %d %ld %s %s paused %d root %d %lu\n", s.wantsScreenSpaceReflection, (long)s.screenSpaceReflectionSampleCount, number(s.screenSpaceReflectionMaximumDistance), number(s.screenSpaceReflectionStride),
	       s.paused, s.rootNode != nil, (unsigned long)s.rootNode.childNodes.count);
	for (NSString *key in @[ SCNSceneStartTimeAttributeKey, SCNSceneEndTimeAttributeKey, SCNSceneFrameRateAttributeKey, SCNSceneUpAxisAttributeKey ]) {
		id value = [s attributeForKey:key]; printf(" %s", key.UTF8String); if ([value isKindOfClass:NSValue.class] && ![value isKindOfClass:NSNumber.class]) v3("", [value SCNVector3Value]); else printf(" %s", [value description].UTF8String);
	}
	puts("");
}
int main(void)
{
	setvbuf(stdout, NULL, _IOLBF, 0);
	section("a new scene", ^{
		SCNScene *s = [SCNScene scene]; scene(s); printf("%s %d %d %s\n", plain(s.description).UTF8String, s.rootNode == s.rootNode, s.rootNode.name == nil, plain(s.rootNode.description).UTF8String); showArchive(s);
	});
	section("a scene", ^{
		SCNScene *s = [SCNScene scene]; SCNNode *a = [SCNNode node]; a.name = @"a"; a.position = SCNVector3Make(1, 2, 3); [s.rootNode addChildNode:a]; a.light = [SCNLight light]; a.camera = [SCNCamera camera];
		a.geometry = [SCNGeometry geometry]; a.geometry.firstMaterial = [SCNMaterial material]; a.geometry.firstMaterial.diffuse.contents = NSColor.redColor;
		s.fogStartDistance = 5; s.fogEndDistance = 50; s.fogDensityExponent = 2; s.fogColor = NSColor.redColor; s.wantsScreenSpaceReflection = YES; s.screenSpaceReflectionSampleCount = 32; s.paused = YES;
		[s setAttribute:@5 forKey:SCNSceneEndTimeAttributeKey]; [s setAttribute:@30 forKey:SCNSceneFrameRateAttributeKey]; [s setAttribute:[NSValue valueWithSCNVector3:SCNVector3Make(0, 0, 1)] forKey:SCNSceneUpAxisAttributeKey];
		[s setAttribute:@"x" forKey:@"own"]; printf("%s %d\n", [[s attributeForKey:@"own"] description].UTF8String, [s attributeForKey:@"none"] == nil); scene(s); showArchive(s);
		s = again(s); scene(s); a = [s.rootNode childNodeWithName:@"a" recursively:YES]; printf("%d %d %d %d", a.light != nil, a.camera != nil, a.geometry.materials.count == 1, s.rootNode.childNodes[0] == a); v3("", a.position); rgb(a.geometry.firstMaterial.diffuse.contents); printf(" %s", [[s attributeForKey:@"own"] description].UTF8String);
		[s setAttribute:nil forKey:@"own"]; printf(" %d", [s attributeForKey:@"own"] == nil);
	});
	section("its background", ^{
		SCNScene *s = [SCNScene scene]; for (SCNMaterialProperty *p in @[ s.background, s.lightingEnvironment ]) { printf("%s %s %ld %ld %ld %ld\n", plain(p.description).UTF8String, number(p.intensity), (long)p.minificationFilter, (long)p.mipFilter, (long)p.wrapS, (long)p.textureComponents); }
		printf("%d", s.background == s.background); s.background.contents = NSColor.blueColor; s.lightingEnvironment.contents = @"sky.hdr"; s.lightingEnvironment.intensity = 2; showArchive(s); s = again(s); rgb(s.background.contents); rgb(s.lightingEnvironment.contents); printf(" %s", number(s.lightingEnvironment.intensity));
	});
	section("pausing, and other values", ^{
		SCNScene *s = [SCNScene scene]; s.paused = YES; printf("%d", s.rootNode.paused); s.rootNode.paused = NO; printf(" %d", s.paused); s.rootNode.paused = YES; printf(" %d", s.paused); s.paused = NO; printf(" %d", s.rootNode.paused);
		[s setAttribute:@"zz" forKey:SCNSceneEndTimeAttributeKey]; [s setAttribute:nil forKey:SCNSceneFrameRateAttributeKey]; printf(" %s %s", [[s attributeForKey:SCNSceneEndTimeAttributeKey] description].UTF8String, [[s attributeForKey:SCNSceneFrameRateAttributeKey] description].UTF8String);
	});
	section("names", ^{
		for (NSString *s in @[ SCNSceneStartTimeAttributeKey, SCNSceneEndTimeAttributeKey, SCNSceneFrameRateAttributeKey, SCNSceneUpAxisAttributeKey, SCNErrorDomain, SCNSceneExportDestinationURL ]) printf(" %s", s.UTF8String);
		printf(" %d", [SCNScene supportsSecureCoding]);
	});
	return 0;
}
