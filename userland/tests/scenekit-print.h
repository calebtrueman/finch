/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* What SceneKit's tests share: printing vectors and archives the same way each time. */
#import <SceneKit/SceneKit.h>
#import <AppKit/AppKit.h>
#include <simd/simd.h>
#include <math.h>
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
#pragma clang diagnostic ignored "-Wnonnull"
#pragma clang diagnostic ignored "-Wunused-function"

static int digits = 5;
static const char *number(double v)
{
	static char texts[64][32];
	static int next;
	char *text = texts[next++ % 64];
	if (fabs(v) < 5e-6) v = 0;	/* and no -0 */
	snprintf(text, 32, "%.*g", digits, v);
	return text;
}
static void v3(const char *name, SCNVector3 v) { printf(" %s(%s %s %s)", name, number(v.x), number(v.y), number(v.z)); }
static void v4(const char *name, SCNVector4 v) { printf(" %s(%s %s %s %s)", name, number(v.x), number(v.y), number(v.z), number(v.w)); }
static void m4(const char *name, SCNMatrix4 m)
{
	const CGFloat *p = &m.m11;
	printf(" %s[", name);
	for (int i = 0; i < 16; i++) printf("%s%s", number(p[i]), i == 15 ? "]" : i % 4 == 3 ? " | " : " ");
}
static NSString *plain(NSString *s)
{
	if (!s) return @"(null)";
	return [[NSRegularExpression regularExpressionWithPattern:@"0x[0-9a-f]+" options:0 error:nil]
		stringByReplacingMatchesInString:s options:0 range:NSMakeRange(0, s.length) withTemplate:@"PTR"];
}
static void section(const char *name, void (^block)(void))
{
	printf("== %s\n", name);
	@autoreleasepool {
		@try { block(); } @catch (NSException *e) { printf(" %s", e.name.UTF8String); }
	}
	puts("");
}

/* An archive as its objects refer to each other, with the short data in it as floats. */
static void show(id o, NSArray *objects, int depth, NSMutableSet *open)
{
	NSString *text = [o description];
	if ([text hasPrefix:@"<CFKeyedArchiverUID"]) {
		NSUInteger at = [text rangeOfString:@"value = "].location;
		NSNumber *index = @([[text substringFromIndex:at + 8] integerValue]);
		if ([open containsObject:index]) { printf("(above)\n"); return; }
		[open addObject:index];
		show(objects[index.unsignedIntegerValue], objects, depth, open);
		[open removeObject:index];
		return;
	}
	if ([o isKindOfClass:NSDictionary.class]) {
		if (o[@"NS.objects"] && !o[@"NS.keys"]) {
			NSArray *all = o[@"NS.objects"];
			printf("%lu of\n", (unsigned long)all.count);
			for (id one in all) { printf("%*s- ", depth * 2, ""); show(one, objects, depth + 1, open); }
			return;
		}
		if (o[@"NS.keys"]) {
			NSMutableDictionary *pairs = [NSMutableDictionary new];
			for (NSUInteger i = 0; i < [o[@"NS.keys"] count]; i++) {
				NSInteger k = [[[o[@"NS.keys"][i] description] componentsSeparatedByString:@"value = "].lastObject integerValue];
				pairs[[objects[(NSUInteger)k] description]] = o[@"NS.objects"][i];
			}
			o = pairs;
		}
		if (o[@"NSColorSpace"]) { printf("a color\n"); return; }	/* the profile and the exposure are AppKit's */
		if (o[@"NS.data"]) { printf("data\n"); return; }
		printf("{\n");
		for (NSString *key in [[o allKeys] sortedArrayUsingSelector:@selector(compare:)]) {
			id value = o[key];
			if ([@[ @"$classname", @"$hints", @"sRGB" ] containsObject:key]) continue;	/* (macOS says sRGB now and then) */
			printf("%*s%s: ", depth * 2, "", key.UTF8String);
			if ([key isEqual:@"$classes"]) { printf("%s\n", [value firstObject] ? [[value firstObject] UTF8String] : ""); continue; }
			show(value, objects, depth + 1, open);
		}
		return;
	}
	if ([o isKindOfClass:NSData.class]) {
		if ([o length] > 256 || [o length] % 4) { printf("data\n"); return; }
		const float *f = [o bytes];
		for (NSUInteger i = 0; i < [o length] / 4; i++) printf("%s ", number(f[i]));
		puts("");
		return;
	}
	if ([o isKindOfClass:NSNumber.class]) { printf("%s\n", number([o doubleValue])); return; }
	printf("%s\n", [plain([o description]) stringByReplacingOccurrencesOfString:@"\n" withString:@" "].UTF8String);
}
static NSData *archive(id root)
{
	NSError *error = nil;
	NSData *data = [NSKeyedArchiver archivedDataWithRootObject:root requiringSecureCoding:YES error:&error];
	if (!data) printf("no archive: %s %ld\n", error.domain.UTF8String, (long)error.code);
	return data;
}
static void showArchive(id root)
{
	NSData *data = archive(root);
	if (!data) return;
	NSDictionary *all = [NSPropertyListSerialization propertyListWithData:data options:0 format:nil error:nil];
	int before = digits;
	digits = 4;	/* the archived rotation is computed */
	show(all[@"$top"][@"root"], all[@"$objects"], 1, [NSMutableSet new]);
	digits = before;
}
static id again(id root)
{
	NSError *error = nil;
	id back = [NSKeyedUnarchiver unarchivedObjectOfClass:[root class] fromData:archive(root) error:&error];
	if (!back) printf("not read: %s %ld\n", error.domain.UTF8String, (long)error.code);
	return back;
}
/* A color's parts in sRGB. */
static void rgb(id color)
{
	if (![color isKindOfClass:NSColor.class]) { printf(" %s", plain([color description]).UTF8String); return; }
	NSColor *c = [color colorUsingColorSpace:NSColorSpace.extendedSRGBColorSpace];
	printf(" rgb(%s %s %s %s)", number(c.redComponent), number(c.greenComponent), number(c.blueComponent), number(c.alphaComponent));
}
