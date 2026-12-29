/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * SceneKit's scenes in files (.scn, .scnz): what is written, what is read, what is refused; nodes that stand for a file; and
 * animations and actions in archives. The same on macOS and on Finch. Everything is in a new folder of its own.
 */
#include "scenekit-print.h"

@interface Foreign : NSObject <NSSecureCoding> @end
@implementation Foreign
+ (BOOL)supportsSecureCoding { return YES; }
- (void)encodeWithCoder:(NSCoder *)c { [c encodeInt:1 forKey:@"x"]; }
- (instancetype)initWithCoder:(NSCoder *)c { printf(" (decoded!)"); return [super init]; }
@end

static NSString *folder;
static NSURL *file(NSString *name) { return [NSURL fileURLWithPath:[folder stringByAppendingPathComponent:name]]; }
static SCNScene *sample(void)
{
	SCNScene *s = [SCNScene scene]; SCNNode *a = [SCNNode nodeWithGeometry:[SCNBox boxWithWidth:1 height:2 length:3 chamferRadius:0]]; a.name = @"box"; a.position = SCNVector3Make(1, 2, 3);
	a.geometry.firstMaterial.diffuse.contents = NSColor.redColor; SCNNode *b = [SCNNode node]; b.name = @"light"; b.light = [SCNLight light]; b.light.intensity = 500; [a addChildNode:b]; [s.rootNode addChildNode:a]; s.fogEndDistance = 9; return s;
}
static void tell(SCNScene *s)
{
	if (!s) { printf(" no scene"); return; }
	SCNNode *a = [s.rootNode childNodeWithName:@"box" recursively:YES], *b = [s.rootNode childNodeWithName:@"light" recursively:YES];
	printf(" %s children %lu %s %s %s at", s.className.UTF8String, (unsigned long)s.rootNode.childNodes.count, a.geometry.className.UTF8String, number(((SCNBox *)a.geometry).length), number(b.light.intensity)); v3("", a.position);
	printf(" fog %s", number(s.fogEndDistance)); rgb(a.geometry.firstMaterial.diffuse.contents);
}
static void refused(const char *what, NSURL *url)
{
	NSError *e = nil; SCNScene *s = [SCNScene sceneWithURL:url options:nil error:&e];
	printf("\n %s: %d %s %ld url %d", what, s != nil, e.domain.UTF8String, (long)e.code, [[e.userInfo[NSURLErrorKey] lastPathComponent] isEqual:url.lastPathComponent]);
}
static CABasicAnimation *moves(NSString *path, id from, id to) { CABasicAnimation *b = [CABasicAnimation animationWithKeyPath:path]; b.fromValue = from; b.toValue = to; b.duration = 2; return b; }
static NSValue *vector(double x, double y, double z) { return [NSValue valueWithSCNVector3:SCNVector3Make(x, y, z)]; }
static void values(id v)
{
	if ([v isKindOfClass:NSArray.class]) { for (id one in v) values(one); return; }
	if (!v || [v isKindOfClass:NSNumber.class]) { printf(" %s", v ? number([v doubleValue]) : "-"); return; }
	if (!strcmp([v objCType], @encode(CATransform3D))) { SCNMatrix4 m = [v SCNMatrix4Value]; printf(" [%s %s %s]", number(m.m11), number(m.m41), number(m.m44)); return; }
	if (!strcmp([v objCType], @encode(NSPoint))) { printf(" (%s %s)", number([v pointValue].x), number([v pointValue].y)); return; }
	v3("", [v SCNVector3Value]);
}
static void animation(CAAnimation *a)
{
	printf(" %s %s %s %s %d %s %s %s %d", number(a.duration), number(a.repeatCount), number(a.beginTime), number(a.timeOffset), a.autoreverses, a.fillMode.UTF8String, number(a.speed), number(a.fadeInDuration), a.timingFunction != nil);
	if ([a isKindOfClass:CAPropertyAnimation.class]) printf(" %s %d %d", ((CAPropertyAnimation *)a).keyPath.UTF8String, ((CAPropertyAnimation *)a).additive, ((CAPropertyAnimation *)a).cumulative);
	if ([a isKindOfClass:CABasicAnimation.class]) { CABasicAnimation *b = (id)a; values(b.fromValue); values(b.toValue); values(b.byValue); }
	if ([a isKindOfClass:CAKeyframeAnimation.class]) { CAKeyframeAnimation *k = (id)a;  values(k.values); values(k.keyTimes); }
	if ([a isKindOfClass:CAAnimationGroup.class]) for (CAAnimation *one in ((CAAnimationGroup *)a).animations) { printf("\n    "); animation(one); }
}
int main(void)
{
	setvbuf(stdout, NULL, _IOLBF, 0);
	@autoreleasepool {
		folder = [NSTemporaryDirectory() stringByAppendingPathComponent:[@"finch-scenekit-" stringByAppendingString:NSUUID.UUID.UUIDString]];
		if (![NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:NO attributes:nil error:NULL]) { puts("no folder"); return 1; }
	}
	section("writing", ^{
		for (NSString *kind in @[ @"scn", @"scnz", @"SCN" ]) {
			__block int calls = 0; __block float last = -1; BOOL ok = [sample() writeToURL:file([@"a." stringByAppendingString:kind]) options:nil delegate:nil progressHandler:^(float p, NSError *e, BOOL *stop) { calls++; last = p; }];
			printf(" %s %d calls %d %s", kind.UTF8String, ok, calls, number(last));
		}
		NSDictionary *plist = [NSPropertyListSerialization propertyListWithData:[NSData dataWithContentsOfURL:file(@"a.scn")] options:0 format:nil error:nil];
		printf(" %s %s", [plist[@"$archiver"] UTF8String], [[plist[@"$top"] allKeys] componentsJoinedByString:@" "].UTF8String);
		NSData *packed = [NSData dataWithContentsOfURL:file(@"a.scnz")]; packed = [packed decompressedDataUsingAlgorithm:NSDataCompressionAlgorithmZlib error:nil]; printf(" %.6s", (const char *)packed.bytes);
		printf(" again %d nowhere %d", [sample() writeToURL:file(@"a.scn") options:nil delegate:nil progressHandler:nil], [sample() writeToURL:file(@"none/a.scn") options:nil delegate:nil progressHandler:^(float p, NSError *e, BOOL *stop) { printf(" %s %s %ld", number(p), e.domain.UTF8String, (long)e.code); }]);
		printf(" unknown %d", [sample() writeToURL:file(@"a.unknown") options:nil delegate:nil progressHandler:^(float p, NSError *e, BOOL *stop) { printf(" %s error %d", number(p), e != nil); }]);
	});
	section("reading", ^{
		for (NSString *kind in @[ @"scn", @"scnz" ]) tell([SCNScene sceneWithURL:file([@"a." stringByAppendingString:kind]) options:nil error:nil]);
		SCNSceneSource *s = [SCNSceneSource sceneSourceWithURL:file(@"a.scn") options:nil]; printf("\n url %d data %d", s.url != nil, s.data != nil); __block int calls = 0;
		SCNScene *one = [s sceneWithOptions:nil statusHandler:^(float p, SCNSceneSourceStatus state, NSError *e, BOOL *stop) { calls++; }]; tell(one); printf(" calls %d again %d", calls, [s sceneWithOptions:nil error:nil] == one);
		printf(" %lu %d %d %lu", (unsigned long)[s identifiersOfEntriesWithClass:SCNNode.class].count, [s propertyForKey:SCNSceneSourceAssetUnitKey] != nil, [s entryWithIdentifier:@"box" withClass:SCNNode.class] != nil, (unsigned long)[s entriesPassingTest:^BOOL(id entry, NSString *i, BOOL *stop) { return YES; }].count);
		s = [SCNSceneSource sceneSourceWithData:[NSData dataWithContentsOfURL:file(@"a.scn")] options:nil]; printf("\n url %d data %d", s.url != nil, s.data != nil); tell([s sceneWithOptions:nil error:nil]);
		s = [SCNSceneSource sceneSourceWithData:[NSKeyedArchiver archivedDataWithRootObject:sample() requiringSecureCoding:YES error:nil] options:nil]; tell([s sceneWithOptions:nil error:nil]);
		SCNNode *n = sample().rootNode.childNodes[0]; s = [SCNSceneSource sceneSourceWithData:[NSKeyedArchiver archivedDataWithRootObject:n requiringSecureCoding:YES error:nil] options:nil]; tell([s sceneWithOptions:nil error:nil]);
		printf(" named %d %d", [SCNScene sceneNamed:@"finch-no-such.scn"] != nil, [SCNScene sceneNamed:@"finch-no-such.scn" inDirectory:@"x" options:nil] != nil);
	});
	section("what is refused", ^{
		refused("missing", file(@"none.scn")); [@"garbage" writeToURL:file(@"g.scn") atomically:NO encoding:NSUTF8StringEncoding error:nil]; refused("garbage", file(@"g.scn"));
		[NSData.data writeToURL:file(@"e.scn") atomically:NO]; refused("empty", file(@"e.scn")); [@"garbage" writeToURL:file(@"g.foo") atomically:NO encoding:NSUTF8StringEncoding error:nil]; printf("\n unknown %d", [SCNScene sceneWithURL:file(@"g.foo") options:nil error:nil] != nil);
		[[NSKeyedArchiver archivedDataWithRootObject:@"hello" requiringSecureCoding:NO error:nil] writeToURL:file(@"s.scn") atomically:NO]; refused("a string", file(@"s.scn"));
		[[NSKeyedArchiver archivedDataWithRootObject:[SCNBox new] requiringSecureCoding:NO error:nil] writeToURL:file(@"b.scn") atomically:NO]; refused("a box", file(@"b.scn"));
		SCNScene *s = sample(); [s setAttribute:[Foreign new] forKey:@"mine"]; printf("\n written %d", [s writeToURL:file(@"f.scn") options:nil delegate:nil progressHandler:nil]); refused("somebody's class", file(@"f.scn"));
		NSData *whole = [NSData dataWithContentsOfURL:file(@"a.scn")]; [[whole subdataWithRange:NSMakeRange(0, whole.length / 2)] writeToURL:file(@"h.scn") atomically:NO]; printf("\n half %d", [SCNScene sceneWithURL:file(@"h.scn") options:nil error:nil] != nil);	/* (macOS gives no error) */
		SCNSceneSource *q = [SCNSceneSource sceneSourceWithURL:file(@"none.scn") options:nil]; printf("\n source %d", q != nil);
		[q sceneWithOptions:nil statusHandler:^(float p, SCNSceneSourceStatus state, NSError *e, BOOL *stop) { printf(" status %s %ld %ld", number(p), (long)state, (long)e.code); }];
		NSError *e = nil; q = [SCNSceneSource sceneSourceWithData:[@"zz" dataUsingEncoding:NSUTF8StringEncoding] options:nil]; printf(" data %d %d", q != nil, [q sceneWithOptions:nil error:&e] != nil); printf(" %s %ld", e.domain.UTF8String, (long)e.code);
	});
	section("nodes that stand for a file", ^{
		SCNReferenceNode *r = [SCNReferenceNode referenceNodeWithURL:file(@"a.scn")]; printf("%ld loaded %d children %lu", (long)r.loadingPolicy, r.loaded, (unsigned long)r.childNodes.count);
		[r load]; printf(" loaded %d %lu %s", r.loaded, (unsigned long)r.childNodes.count, r.childNodes.firstObject.name.UTF8String); [r load]; printf(" again %lu", (unsigned long)r.childNodes.count);
		SCNReferenceNode *c = [r clone]; printf(" clone %s %d %lu %d", c.className.UTF8String, c.loaded, (unsigned long)c.childNodes.count, [c.referenceURL isEqual:r.referenceURL]); [r unload]; printf(" unloaded %d %lu", r.loaded, (unsigned long)r.childNodes.count);
		r.name = @"ref"; [r addChildNode:[SCNNode node]]; SCNScene *s = [SCNScene scene]; [s.rootNode addChildNode:r]; [s writeToURL:file(@"r.scn") options:nil delegate:nil progressHandler:nil];
		c = (id)[[SCNScene sceneWithURL:file(@"r.scn") options:nil error:nil].rootNode childNodeWithName:@"ref" recursively:YES]; printf("\n read %s %d %lu %s", c.className.UTF8String, c.loaded, (unsigned long)c.childNodes.count, c.referenceURL.lastPathComponent.UTF8String);
		r.loadingPolicy = SCNReferenceLoadingPolicyOnDemand; [s writeToURL:file(@"r.scn") options:nil delegate:nil progressHandler:nil];
		c = (id)[[SCNScene sceneWithURL:file(@"r.scn") options:nil error:nil].rootNode childNodeWithName:@"ref" recursively:YES]; printf(" on demand %ld %d %lu", (long)c.loadingPolicy, c.loaded, (unsigned long)c.childNodes.count); [c load]; printf(" %d %lu", c.loaded, (unsigned long)c.childNodes.count);
		r = [SCNReferenceNode referenceNodeWithURL:file(@"none.scn")]; [r load]; printf(" missing %d", r.loaded); r.referenceURL = file(@"a.scn"); [r load]; printf(" %d %lu", r.loaded, (unsigned long)r.childNodes.count);
	});
	section("animations", ^{
		SCNNode *n = [SCNNode node]; CABasicAnimation *all = moves(@"position.y", @1, @2); all.additive = all.cumulative = all.autoreverses = all.usesSceneTimeBase = YES; all.beginTime = 3; all.timeOffset = .5; all.speed = 2; all.repeatCount = 4; all.fillMode = kCAFillModeBoth; all.fadeInDuration = .25;
		all.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseIn]; [n addAnimation:all forKey:@"all"]; [n addAnimation:moves(@"opacity", @.25, @.5) forKey:@"fade"]; [n addAnimation:moves(@"position", vector(1, 2, 3), vector(4, 5, 6)) forKey:@"move"];
		[n addAnimation:moves(@"transform", [NSValue valueWithSCNMatrix4:SCNMatrix4Identity], [NSValue valueWithSCNMatrix4:SCNMatrix4MakeTranslation(1, 2, 3)]) forKey:@"matrix"]; [n addAnimation:moves(@"hidden", @NO, @NO) forKey:@"hide"];	/* (macOS reads YES back as NO, a discrete one as linear, and a property's key path with its prefix) */
		CAKeyframeAnimation *k = [CAKeyframeAnimation animationWithKeyPath:@"position"]; k.duration = 3; k.values = @[ vector(1, 2, 3), vector(4, 5, 6), vector(7, 8, 9) ]; k.keyTimes = @[ @0, @.25, @1 ]; [n addAnimation:k forKey:@"key"]; k = [k copy]; k.keyTimes = nil; k.calculationMode = kCAAnimationDiscrete; [n addAnimation:k forKey:@"steps"];
		CAAnimationGroup *g = [CAAnimationGroup animation]; g.duration = 4; g.animations = @[ moves(@"opacity", @0, @1), moves(@"scale.x", @1, @2) ]; [n addAnimation:g forKey:@"group"]; SCNAnimationPlayer *p = [n animationPlayerForKey:@"fade"]; p.speed = .5; p.paused = YES;
		showArchive(n); n = again(n); for (NSString *key in [n.animationKeys sortedArrayUsingSelector:@selector(compare:)]) { printf(" %s:", key.UTF8String); animation([n animationForKey:key]); p = [n animationPlayerForKey:key]; printf(" player %d %s\n", p.paused, number(p.speed)); }
		SCNMaterial *m = [SCNMaterial material]; [m.diffuse addAnimation:moves(@"intensity", @.25, @.5) forKey:@"i"]; [m addAnimation:moves(@"shininess", @.25, @.5) forKey:@"s"]; showArchive(m); m = again(m); printf(" %s", number([m.diffuse animationForKey:@"i"].duration)); animation([m animationForKey:@"s"]);
		for (id<SCNAnimatable, NSSecureCoding> o in @[ [SCNLight light], [SCNCamera camera], [SCNSphere sphereWithRadius:1] ]) { NSString *path = [(id)o isKindOfClass:SCNLight.class] ? @"intensity" : [(id)o isKindOfClass:SCNCamera.class] ? @"fieldOfView" : @"radius"; [o addAnimation:moves(path, @.25, @.5) forKey:@"a"]; animation([again(o) animationForKey:@"a"]); }
	});
	section("animations in files", ^{
		for (id a in @[ moves(@"opacity", @0, @1), [SCNAnimation animationWithCAAnimation:moves(@"opacity", @0, @1)] ]) {
			[[NSKeyedArchiver archivedDataWithRootObject:a requiringSecureCoding:NO error:nil] writeToURL:file(@"a.caanimation") atomically:NO]; SCNAnimation *b = [SCNAnimation animationWithContentsOfURL:file(@"a.caanimation")]; printf(" %s %s %s", b.className.UTF8String, b.keyPath.UTF8String, number(b.duration));
		}
		printf(" a scene %d nothing %d named %d", [SCNAnimation animationWithContentsOfURL:file(@"a.scn")] != nil, [SCNAnimation animationWithContentsOfURL:file(@"none")] != nil, [SCNAnimation animationNamed:@"finch-no-such"] != nil);
	});
	section("actions", ^{
		SCNNode *n = [SCNNode node]; [n runAction:[SCNAction repeatActionForever:[SCNAction rotateByX:0 y:1 z:0 duration:2]] forKey:@"turn"]; [n runAction:[SCNAction fadeOutWithDuration:1] forKey:@"fade"]; n = again(n);
		printf("%s", [[n.actionKeys sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@" "].UTF8String); printf(" %s %s", number([n actionForKey:@"fade"].duration), [n actionForKey:@"turn"].duration > 1e6 ? "forever" : number([n actionForKey:@"turn"].duration));
	});
	section("names", ^{
		for (NSString *s in @[ SCNSceneSourceAssetContributorsKey, SCNSceneSourceAssetCreatedDateKey, SCNSceneSourceAssetModifiedDateKey, SCNSceneSourceAssetUpAxisKey, SCNSceneSourceAssetUnitKey, SCNSceneSourceAssetAuthoringToolKey, SCNSceneSourceAssetAuthorKey, SCNSceneSourceAssetUnitNameKey, SCNSceneSourceAssetUnitMeterKey,
			SCNSceneSourceCreateNormalsIfAbsentKey, SCNSceneSourceCheckConsistencyKey, SCNSceneSourceFlattenSceneKey, SCNSceneSourceUseSafeModeKey, SCNSceneSourceAssetDirectoryURLsKey, SCNSceneSourceOverrideAssetURLsKey, SCNSceneSourceStrictConformanceKey, SCNSceneSourceConvertUnitsToMetersKey, SCNSceneSourceConvertToYUpKey, SCNSceneSourceAnimationImportPolicyKey, SCNSceneSourceLoadingOptionPreserveOriginalTopology,
			SCNSceneSourceAnimationImportPolicyPlay, SCNSceneSourceAnimationImportPolicyPlayRepeatedly, SCNSceneSourceAnimationImportPolicyDoNotPlay, SCNSceneSourceAnimationImportPolicyPlayUsingSceneTimeBase, SCNDetailedErrorsKey, SCNConsistencyElementIDErrorKey, SCNConsistencyElementTypeErrorKey, SCNConsistencyLineNumberErrorKey ]) printf(" %s", s.UTF8String);
	});
	[NSFileManager.defaultManager removeItemAtPath:folder error:NULL];
	return 0;
}
