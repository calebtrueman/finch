/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * SpriteKit's texture atlases, to compare Apple's framework and Finch's: the packed ones (.atlasc)
 * and the sprite atlases of asset catalogs. They are looked for in the main bundle, so the test
 * makes itself an app in a temporary folder, with an atlas that it draws and lists as Xcode does,
 * and the catalog of assets-test.xcassets, which it carries, and runs that.
 */
#import <CoreImage/CoreImage.h>
#import <ImageIO/ImageIO.h>
#import <SpriteKit/SpriteKit.h>
#import <mach-o/dyld.h>
#import <mach-o/getsect.h>
#import <mach-o/ldsyms.h>
#import <spawn.h>
#import <sys/wait.h>

extern char **environ;
#define P(format, ...) printf("%s\n", [NSString stringWithFormat:format, ##__VA_ARGS__].UTF8String)

/* --- making the atlas --- */

static NSString *folder;

/* Four colours: red and blue above yellow and green; on a sheet perhaps turned a quarter to the right. */
static void quarters(CGContextRef c, double height, CGRect r, BOOL turned)
{
	static const double colors[4][3] = { { 1, 0, 0 }, { 0, 0, 1 }, { 1, 1, 0 }, { 0, 1, 0 } };
	static const int right[4] = { 2, 0, 3, 1 };
	for (int i = 0; i < 4; i++) {
		const double *k = colors[turned ? right[i] : i];
		double w = r.size.width / 2, h = r.size.height / 2;
		CGContextSetRGBFillColor(c, k[0], k[1], k[2], 1);
		CGContextFillRect(c, CGRectMake(r.origin.x + i % 2 * w, height - r.origin.y - r.size.height + (i < 2) * h, w, h));
	}
}

static CGContextRef sheet(int width, int height)
{
	CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
	CGContextRef c = CGBitmapContextCreate(NULL, width, height, 8, 0, space, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
	CGColorSpaceRelease(space);
	return c;
}

static void save(CGContextRef c, NSString *path)
{
	CGImageRef image = CGBitmapContextCreateImage(c);
	CGImageDestinationRef to = CGImageDestinationCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], CFSTR("public.png"), 1, NULL);
	CGImageDestinationAddImage(to, image, NULL);
	CGImageDestinationFinalize(to);
	CFRelease(to);
	CGImageRelease(image);
	CGContextRelease(c);
}

static NSDictionary *entry(CGContextRef c, NSString *name, CGRect on, BOOL turned, CGPoint offset, CGSize size)
{
	quarters(c, CGBitmapContextGetHeight(c), on, turned);
	return @{ @"name" : name, @"textureRect" : NSStringFromRect(on), @"textureRotated" : @(turned), @"spriteOffset" : NSStringFromPoint(offset), @"spriteSourceSize" : NSStringFromSize(size), @"isFullyOpaque" : @YES, @"aliases" : @[] };
}

static void write_atlas(void)
{
	NSString *atlas = [folder stringByAppendingPathComponent:@"Plants.atlasc"];
	[NSFileManager.defaultManager createDirectoryAtPath:atlas withIntermediateDirectories:YES attributes:nil error:NULL];
	CGContextRef one = sheet(80, 60), two = sheet(60, 40);
	NSArray *first = @[
		entry(one, @"bush.png", CGRectMake(1, 1, 20, 12), NO, CGPointZero, CGSizeMake(20, 12)),
		entry(one, @"seed.png", CGRectMake(1, 15, 18, 10), NO, CGPointMake(5, 2), CGSizeMake(30, 24)),
		entry(one, @"vine.png", CGRectMake(24, 1, 8, 50), YES, CGPointZero, CGSizeMake(50, 8)),
		entry(one, @"moss.png", CGRectMake(40, 4, 12, 20), YES, CGPointMake(1, 3), CGSizeMake(26, 20)),
	];
	NSArray *second = @[
		entry(two, @"bush@2x.png", CGRectMake(2, 2, 40, 24), NO, CGPointZero, CGSizeMake(40, 24)),
		entry(two, @"rock@2x.png", CGRectMake(44, 2, 12, 16), NO, CGPointMake(4, 8), CGSizeMake(20, 28)),
	];
	save(one, [atlas stringByAppendingPathComponent:@"Plants.1.png"]);
	save(two, [atlas stringByAppendingPathComponent:@"Plants.1@2x.png"]);
	[@{ @"format" : @"APPL", @"version" : @1, @"images" : @[
		@{ @"path" : @"Plants.1.png", @"size" : @"{80, 60}", @"subimages" : first },
		@{ @"path" : @"Plants.1@2x.png", @"size" : @"{60, 40}", @"subimages" : second },
	] } writeToFile:[atlas stringByAppendingPathComponent:@"Plants.plist"] atomically:YES];
	/* a file of its own, one with the name of a picture in the atlas, and a folder that wasn't packed */
	CGContextRef c = sheet(16, 10);
	quarters(c, 10, CGRectMake(0, 0, 16, 10), NO);
	save(c, [folder stringByAppendingPathComponent:@"loose.png"]);
	c = sheet(10, 10);
	quarters(c, 10, CGRectMake(0, 0, 10, 10), NO);
	save(c, [folder stringByAppendingPathComponent:@"moss.png"]);
	NSString *plain = [folder stringByAppendingPathComponent:@"Plain.atlas"];
	[NSFileManager.defaultManager createDirectoryAtPath:plain withIntermediateDirectories:YES attributes:nil error:NULL];
	c = sheet(10, 10);
	save(c, [plain stringByAppendingPathComponent:@"empty.png"]);
	unsigned long size;
	uint8_t *catalog = getsectiondata(&_mh_execute_header, "__DATA", "__catalog", &size);
	[[NSData dataWithBytes:catalog length:size] writeToFile:[folder stringByAppendingPathComponent:@"Assets.car"] atomically:YES];
}

/* --- reading it --- */

static SKView *view;

/* What is there, in points from the middle, and the colours of its quarters. */
static NSString *looks(CGImageRef image, double wide)
{
	if (image == NULL) return @"none";
	int w = (int)CGImageGetWidth(image), h = (int)CGImageGetHeight(image), x0 = w, x1 = -1, y0 = h, y1 = -1;
	CGContextRef c = sheet(w, h);
	CGContextDrawImage(c, CGRectMake(0, 0, w, h), image);
	const uint8_t *d = CGBitmapContextGetData(c);
	size_t row = CGBitmapContextGetBytesPerRow(c);
	for (int y = 0; y < h; y++)
		for (int x = 0; x < w; x++)
			if (d[y * row + x * 4 + 3] > 127) x0 = MIN(x0, x), x1 = MAX(x1, x), y0 = MIN(y0, y), y1 = MAX(y1, y);
	NSMutableString *s = [NSMutableString string];
	if (x1 < 0) [s appendString:@"empty"];
	else {
		double k = wide / w;
		[s appendFormat:@"%.0f, %.0f, %.0f x %.0f:", x0 * k, y0 * k, (x1 + 1 - x0) * k, (y1 + 1 - y0) * k];
		for (int i = 0; i < 4; i++) {
			int x = x0 + (x1 + 1 - x0) * (i % 2 ? 3 : 1) / 4, y = y0 + (y1 + 1 - y0) * (i / 2 ? 3 : 1) / 4;
			const uint8_t *p = d + y * row + x * 4;
			[s appendFormat:@" %s", p[3] < 128 ? "-" : p[2] > 127 ? "blue" : p[0] > 127 && p[1] > 127 ? "yellow" : p[0] > 127 ? "red" : "green"];
		}
	}
	CGContextRelease(c);
	return s;
}

static NSString *rectOf(CGRect r) { return [NSString stringWithFormat:@"{%.4f, %.4f, %.4f, %.4f}", r.origin.x, r.origin.y, r.size.width, r.size.height]; }
static CGImageRef drawn(SKTexture *t) { return [view textureFromNode:[SKSpriteNode spriteNodeWithTexture:t] crop:CGRectMake(-50, -50, 100, 100)].CGImage; }

static void tell(NSString *what, SKTexture *t)
{
	P(@"%@: %@ size %g x %g, rect %@", what, t, t.size.width, t.size.height, rectOf(t.textureRect));
	CGImageRef image = t.CGImage;
	P(@"  picture %zu x %zu: %@", image ? CGImageGetWidth(image) : 0, image ? CGImageGetHeight(image) : 0, looks(image, image ? CGImageGetWidth(image) : 0));
	P(@"  drawn %@", looks(drawn(t), 100));
}

/* Which picture a name gives when it isn't said whose is a matter of the screen. */
static NSString *forScreen(SKTexture *t, double width)
{
	CGImageRef image = t.CGImage;
	double scale = NSScreen.mainScreen.backingScaleFactor > 1 ? 2 : 1;
	return [NSString stringWithFormat:@"%g x %g, %s", t.size.width, t.size.height, image && CGImageGetWidth(image) == width * scale ? "the screen's" : "not the screen's"];
}

static void packed(void)
{
	SKTextureAtlas *a = [SKTextureAtlas atlasNamed:@"Plants"];
	P(@"names %@", [[a.textureNames sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@" "]);
	NSArray *lines = [[a.description componentsSeparatedByString:@"\n"] sortedArrayUsingSelector:@selector(compare:)];
	for (NSString *line in lines) P(@"  %@", [line stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@", "]]);
	P(@"the same atlas %d, as .atlas %d, as .atlasc %d", a == [SKTextureAtlas atlasNamed:@"Plants"], a == [SKTextureAtlas atlasNamed:@"Plants.atlas"], a == [SKTextureAtlas atlasNamed:@"Plants.atlasc"]);
	for (NSString *name in @[ @"bush.png", @"bush@2x.png", @"bush@2x", @"seed", @"seed.png", @"vine", @"moss", @"rock", @"rock@2x", @"rock.png", @"loose", @"gone" ]) tell(name, [a textureNamed:name]);
	P(@"bush: %@", forScreen([a textureNamed:@"bush"], 20));

	SKTexture *seed = [a textureNamed:@"seed"];
	P(@"a texture for each time %d", seed != [a textureNamed:@"seed"]);
	tell(@"a copy", [seed copy]);
	tell(@"its rect of the sheet", [SKTexture textureWithRect:seed.textureRect inTexture:seed]);
	tell(@"half the sheet", [SKTexture textureWithRect:CGRectMake(0, 0.5, 1, 0.5) inTexture:seed]);
	tell(@"a part of a part", [SKTexture textureWithRect:CGRectMake(0, 0, 0.25, 1) inTexture:[SKTexture textureWithRect:CGRectMake(0.5, 0.5, 0.5, 0.5) inTexture:seed]]);
	tell(@"turned, its rect", [SKTexture textureWithRect:[a textureNamed:@"vine"].textureRect inTexture:[a textureNamed:@"vine"]]);
	SKTexture *inverted = [seed textureByApplyingCIFilter:[CIFilter filterWithName:@"CIColorInvert"]];
	P(@"filtered %@ %g x %g", inverted, inverted.size.width, inverted.size.height);

	/* how it is filtered is the sheet's */
	seed.filteringMode = SKTextureFilteringNearest;
	P(@"nearest: a neighbour %ld, a part %ld, the other sheet %ld", (long)[a textureNamed:@"vine"].filteringMode, (long)[SKTexture textureWithRect:CGRectMake(0, 0, 1, 1) inTexture:seed].filteringMode, (long)[a textureNamed:@"rock"].filteringMode);
	seed.usesMipmaps = YES;
	P(@"mipmaps: a neighbour %d", [a textureNamed:@"vine"].usesMipmaps);

	for (NSString *name in @[ @"seed", @"vine", @"rock" ]) {
		NSData *data = [NSKeyedArchiver archivedDataWithRootObject:[a textureNamed:name] requiringSecureCoding:YES error:NULL];
		SKTexture *back = [NSKeyedUnarchiver unarchivedObjectOfClass:SKTexture.class fromData:data error:NULL];
		P(@"archived: %@ %@ filtering %ld", back, rectOf(back.textureRect), (long)back.filteringMode);
	}
	SKTextureAtlas *back = [NSKeyedUnarchiver unarchivedObjectOfClass:SKTextureAtlas.class fromData:[NSKeyedArchiver archivedDataWithRootObject:a requiringSecureCoding:YES error:NULL] error:NULL];
	P(@"the atlas archived: %lu names", (unsigned long)back.textureNames.count);

	/* a shape of what is seen, not of the sheet */
	SKPhysicsBody *body = [SKPhysicsBody bodyWithTexture:[a textureNamed:@"rock"] size:CGSizeMake(10, 14)];
	P(@"a body's area %.4f", body.area);
}

static void catalog(void)
{
	SKTextureAtlas *a = [SKTextureAtlas atlasNamed:@"Sprites"];
	P(@"names %@", [[a.textureNames sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@" "]);
	P(@"Leaf: %@; with a type %@", forScreen([a textureNamed:@"Leaf"], 30), forScreen([a textureNamed:@"Leaf.png"], 30));
	P(@"  drawn %@", looks(drawn([a textureNamed:@"Leaf"]), 100));
	SKTexture *stem = [a textureNamed:@"Stem"];
	tell(@"Stem", stem);
	tell(@"Leaf@2x", [a textureNamed:@"Leaf@2x"]);
	tell(@"its rect of the sheet", [SKTexture textureWithRect:stem.textureRect inTexture:stem]);
}

static void alone(void)
{
	tell(@"loose", [SKTexture textureWithImageNamed:@"loose"]);
	tell(@"Stem.png alone", [SKTexture textureWithImageNamed:@"Stem.png"]);
	tell(@"Stem alone", [SKTexture textureWithImageNamed:@"Stem"]);
	SKTexture *gradient = [SKTexture textureWithImageNamed:@"Gradient"];
	P(@"not in an atlas: %@ %@", gradient, rectOf(gradient.textureRect));
	tell(@"moss, a file too", [SKTexture textureWithImageNamed:@"moss"]);
	tell(@"vine alone", [SKTexture textureWithImageNamed:@"vine"]);
	SKTexture *a = [SKTexture textureWithImageNamed:@"loose"], *b = [SKTexture textureWithImageNamed:@"loose"];
	a.filteringMode = SKTextureFilteringNearest;
	P(@"by one name: filtering %ld, copy %ld", (long)b.filteringMode, (long)((SKTexture *)[a copy]).filteringMode);
	uint32_t bytes[16] = { 0 };
	SKTexture *data = [SKTexture textureWithData:[NSData dataWithBytes:bytes length:64] size:CGSizeMake(4, 4)];
	SKTexture *part = [SKTexture textureWithRect:CGRectMake(0, 0, 0.5, 0.5) inTexture:data];
	P(@"%@, %@, %@", data, part, [part textureByApplyingCIFilter:[CIFilter filterWithName:@"CIColorInvert"]]);
	for (NSString *name in @[ @"Plain", @"Plain.atlas", @"none" ]) {
		SKTextureAtlas *none = [SKTextureAtlas atlasNamed:name];
		P(@"%@ has %lu names, %@", name, (unsigned long)none.textureNames.count, [none textureNamed:@"empty"]);
	}
	P(@"%@", [SKTextureAtlas atlasNamed:@"none"]);
}

static void preload(void)
{
	for (NSArray *names in @[ @[ @"Sprites" ], @[ @"Plants", @"Sprites", @"none" ] ]) {
		dispatch_semaphore_t done = dispatch_semaphore_create(0);
		[SKTextureAtlas preloadTextureAtlasesNamed:names withCompletionHandler:^(NSError *error, NSArray<SKTextureAtlas *> *found) {
			P(@"preloaded %lu, error %@ %ld %@", (unsigned long)found.count, error.domain, (long)error.code, [error.userInfo[@"missing keys"] componentsJoinedByString:@" "]);
			P(@"  with %@ names", [[[found valueForKeyPath:@"textureNames.@count"] sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@", "]);
			dispatch_semaphore_signal(done);
		}];
		dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
	}
}

int main(int argc, char **argv)
{
	setvbuf(stdout, NULL, _IOLBF, 0);
	@autoreleasepool {
		if (argc > 1) {
			view = [[SKView alloc] initWithFrame:NSMakeRect(0, 0, 100, 100)];
			alone(); /* (first: macOS then finds what was asked for before under some other name too) */
			packed();
			catalog();
			preload();
			return 0;
		}
		NSFileManager *files = NSFileManager.defaultManager;
		NSString *app = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"spritekit-atlas-%d.app", getpid()]];
		folder = [app stringByAppendingPathComponent:@"Contents/Resources"];
		NSString *programs = [app stringByAppendingPathComponent:@"Contents/MacOS"], *program = [programs stringByAppendingPathComponent:@"atlas"];
		[files createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL];
		[files createDirectoryAtPath:programs withIntermediateDirectories:YES attributes:nil error:NULL];
		[@{ @"CFBundleName" : @"Atlas Test", @"CFBundleExecutable" : @"atlas", @"CFBundleIdentifier" : @"org.finch.atlas-test", @"CFBundlePackageType" : @"APPL" } writeToFile:[app stringByAppendingPathComponent:@"Contents/Info.plist"] atomically:YES];
		write_atlas();
		char own[4096];
		uint32_t size = sizeof own;
		_NSGetExecutablePath(own, &size);
		if (![files copyItemAtPath:@(own) toPath:program error:NULL]) printf("can't copy the program\n");
		char *arguments[] = { (char *)program.fileSystemRepresentation, "read", NULL };
		pid_t pid;
		int status = -1;
		if (posix_spawn(&pid, arguments[0], NULL, NULL, arguments, environ) == 0) waitpid(pid, &status, 0);
		printf("ended with %d\n", status);
		[files removeItemAtPath:app error:NULL];
	}
	return 0;
}
