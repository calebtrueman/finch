/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * SpriteKit's tile maps, to compare Apple's framework and Finch's: settings, where
 * tiles are in the four kinds of maps, which tile the rules give each place after
 * changes, pictures and archives. No window. Each rule has one tile here, or none of
 * the others has any weight, for the choice among several is by chance.
 */
#import <SpriteKit/SpriteKit.h>

#define P(format, ...) printf("%s\n", [NSString stringWithFormat:format, ##__VA_ARGS__].UTF8String)
static SKView *view;

/* Four colours: the lower left yellow, the lower right green, the upper left red, the upper right blue; or one. */
static SKTexture *quarters(int w, int h)
{
	NSMutableData *data = [NSMutableData dataWithLength:(NSUInteger)(w * h * 4)];
	uint8_t *p = data.mutableBytes;
	for (int y = 0; y < h; y++)
		for (int x = 0; x < w; x++, p += 4) {
			BOOL right = x >= w / 2, up = y >= h / 2;
			p[0] = right ? 0 : 255, p[1] = up ? 0 : 255, p[2] = right && up ? 255 : 0, p[3] = 255;
		}
	SKTexture *t = [SKTexture textureWithData:data size:CGSizeMake(w, h)];
	t.filteringMode = SKTextureFilteringNearest;
	return t;
}
static SKTexture *plain(int w, int h, int r, int g, int b, int a)
{
	NSMutableData *data = [NSMutableData dataWithLength:(NSUInteger)(w * h * 4)];
	uint8_t *p = data.mutableBytes;
	for (int i = 0; i < w * h; i++, p += 4) p[0] = (uint8_t)(r * a / 255), p[1] = (uint8_t)(g * a / 255), p[2] = (uint8_t)(b * a / 255), p[3] = (uint8_t)a;
	return [SKTexture textureWithData:data size:CGSizeMake(w, h)];
}

static SKTileDefinition *tile(NSString *name)
{
	SKTileDefinition *d = [SKTileDefinition tileDefinitionWithTexture:quarters(4, 4)];
	d.name = name;
	return d;
}
static SKTileGroup *group(NSString *name)
{
	SKTileGroup *g = [SKTileGroup tileGroupWithTileDefinition:tile(name)];
	g.name = name;
	return g;
}

static NSString *size(CGSize s) { return [NSString stringWithFormat:@"%.3f by %.3f", s.width, s.height]; }

/* The names of the tiles, the top row first. */
static void show(NSString *what, SKTileMapNode *m)
{
	P(@"%@:", what);
	for (NSUInteger y = m.numberOfRows; y-- > 0;) {
		NSMutableString *line = [NSMutableString string];
		for (NSUInteger x = 0; x < m.numberOfColumns; x++) {
			SKTileGroup *g = [m tileGroupAtColumn:x row:y];
			SKTileDefinition *d = [m tileDefinitionAtColumn:x row:y];
			[line appendFormat:@" %@", [[NSString stringWithFormat:@"%@%@", g ? g.name : @"-", d ? [d.name isEqual:g.name] ? @"" : [@":" stringByAppendingString:d.name ?: @"?"] : @":-"] stringByPaddingToLength:6 withString:@" " startingAtIndex:0]];
		}
		P(@"%@", line);
	}
}

/* --- settings --- */

static void settings(void)
{
	P(@"== definitions");
	SKTileDefinition *d = [SKTileDefinition tileDefinitionWithTexture:quarters(4, 6)];
	P(@"%lu textures, %lu normal, %@, every %.2f, weight %lu, turned %lu, %d %d, %@, %@", d.textures.count, d.normalTextures.count, size(d.size), d.timePerFrame, d.placementWeight, d.rotation, d.flipVertically, d.flipHorizontally, d.name, d.userData);
	d = [SKTileDefinition tileDefinitionWithTextures:@[ quarters(4, 6), quarters(2, 2) ] size:CGSizeMake(3, 5) timePerFrame:0.25];
	P(@"%lu textures, %@, every %.2f", d.textures.count, size(d.size), d.timePerFrame);
	d = [SKTileDefinition tileDefinitionWithTexture:quarters(4, 6) normalTexture:quarters(4, 6) size:CGSizeMake(1, 2)];
	P(@"%lu normal, %@", d.normalTextures.count, size(d.size));
	d.rotation = 9;
	P(@"turned %lu", d.rotation);
	d.textures = @[ quarters(9, 9) ];
	P(@"%@", size(d.size));
	d = [SKTileDefinition new];
	P(@"%lu textures, %@, weight %lu", d.textures.count, size(d.size), d.placementWeight);

	P(@"== groups and sets");
	SKTileGroup *a = group(@"a"), *b = group(@"b"), *c = group(@"c"), *none = [SKTileGroup emptyTileGroup];
	P(@"%lu rules, for %lu, %lu tiles, %@", a.rules.count, a.rules[0].adjacency, a.rules[0].tileDefinitions.count, a.rules[0].name);
	P(@"empty: %lu rules, one for all %d", none.rules.count, none == [SKTileGroup emptyTileGroup]);
	P(@"copy: %@, same rules %d", [[a copy] name], [[a copy] rules][0] == a.rules[0]);
	SKTileSet *s = [SKTileSet tileSetWithTileGroups:@[ a, b ]];
	P(@"%lu groups, type %lu, %@, %@, %@", s.tileGroups.count, s.type, size(s.defaultTileSize), s.name, s.defaultTileGroup);
	s.defaultTileGroup = b;
	P(@"default is b %d", s.defaultTileGroup == b);
	s.defaultTileGroup = c;
	P(@"another's: %@", s.defaultTileGroup);
	P(@"empty: %lu, %@", [SKTileSet new].tileGroups.count, size([SKTileSet tileSetWithTileGroups:@[]].defaultTileSize));
	P(@"nowhere: %@, %@", [SKTileSet tileSetNamed:@"nowhere"], [SKTileSet tileSetFromURL:[NSURL fileURLWithPath:@"/nowhere.sks"]]);

	P(@"== maps");
	SKTileMapNode *m = [SKTileMapNode tileMapNodeWithTileSet:s columns:3 rows:2 tileSize:CGSizeMake(10, 20)];
	P(@"%@", m);
	P(@"anchor %.2f %.2f, colour %@, %.2f, blend %ld, automapping %d, %@, frame %@", m.anchorPoint.x, m.anchorPoint.y, m.color, m.colorBlendFactor, (long)m.blendMode, m.enableAutomapping, size(m.mapSize), NSStringFromRect(m.frame));
	m.colorBlendFactor = 3;
	P(@"%.2f", m.colorBlendFactor);
	m.colorBlendFactor = -3;
	P(@"%.2f", m.colorBlendFactor);
	m = [SKTileMapNode tileMapNodeWithTileSet:s columns:3 rows:2 tileSize:CGSizeMake(4, 4) tileGroupLayout:@[ a, b, c, a, b, a ]];
	show(@"laid out", m);
	[m setTileGroup:b forColumn:3 row:0];
	[m setTileGroup:b forColumn:0 row:2];
	P(@"outside: %@ %@", [m tileGroupAtColumn:3 row:0], [m tileDefinitionAtColumn:0 row:2]);
	[m setTileGroup:nil forColumn:0 row:0];
	[m setTileGroup:none forColumn:1 row:0];
	[m setTileGroup:b forColumn:2 row:1];
	show(@"changed", m);
	m.numberOfColumns = 4;
	m.numberOfRows = 1;
	show(@"wide", m);
	m.numberOfRows = 3;
	show(@"and high", m);
	[m fillWithTileGroup:a];
	show(@"filled", m);
	[m fillWithTileGroup:c];
	show(@"filled with another's", m);
	[m setTileGroup:nil andTileDefinition:b.rules[0].tileDefinitions[0] forColumn:1 row:1];
	[m setTileGroup:c andTileDefinition:b.rules[0].tileDefinitions[0] forColumn:2 row:1];
	[m setTileGroup:a andTileDefinition:b.rules[0].tileDefinitions[0] forColumn:0 row:0];
	show(@"a's with b's tile", m);
	m.enableAutomapping = NO;
	[m setTileGroup:a andTileDefinition:b.rules[0].tileDefinitions[0] forColumn:0 row:1];
	[m setTileGroup:a andTileDefinition:c.rules[0].tileDefinitions[0] forColumn:0 row:2];
	[m setTileGroup:b forColumn:3 row:0];
	show(@"the same without automapping", m);
	m.tileSet = [SKTileSet tileSetWithTileGroups:@[ b, a ]];
	show(@"another set", m);
	P(@"%@", size(m.tileSize));
	m.tileSet = [SKTileSet tileSetWithTileGroups:@[]];
	show(@"an empty set", m);
	P(@"%@", size(m.tileSize));
	m = [SKTileMapNode new];
	P(@"new: %lu by %lu, %@, set %@", m.numberOfColumns, m.numberOfRows, size(m.tileSize), m.tileSet);
	m.tileSet = s;
	m.numberOfColumns = m.numberOfRows = 2;
	m.tileSize = CGSizeMake(5, 6);
	[m setTileGroup:a forColumn:1 row:1];
	show(@"built up", m);
	P(@"%@", size(m.mapSize));
	m = [[SKTileMapNode alloc] initWithTileSet:s columns:0 rows:3 tileSize:CGSizeMake(3, -5)];
	P(@"%lu by %lu, %@", m.numberOfColumns, m.numberOfRows, size(m.mapSize));
	m.numberOfRows = 1000000000;
	[m fillWithTileGroup:a];
	P(@"%lu by %lu, %@", m.numberOfColumns, m.numberOfRows, [m tileGroupAtColumn:0 row:0]);
}

/* --- places --- */

static void places(void)
{
	P(@"== places");
	for (NSUInteger type = 0; type < 4; type++)
		for (NSUInteger count = 3; count < 5; count++) {
			SKTileMapNode *m = [SKTileMapNode tileMapNodeWithTileSet:[SKTileSet tileSetWithTileGroups:@[ group(@"a") ] tileSetType:type] columns:count rows:count tileSize:CGSizeMake(20, 16)];
			if (count == 4) m.anchorPoint = CGPointMake(0.25, 1);
			P(@"type %lu: tiles %@, all %@", type, size(m.tileSize), size(m.mapSize));
			for (NSUInteger row = 0; row <= count; row++) {
				NSMutableString *line = [NSMutableString string];
				for (NSUInteger column = 0; column <= count; column++) {
					CGPoint p = [m centerOfTileAtColumn:column row:row];
					[line appendFormat:@" (%.2f %.2f)", p.x, p.y];
					/* and back, also from beside the middle */
					for (int i = 0; i < 3; i++) {
						CGPoint q = CGPointMake(p.x + (i == 1 ? 6.3 : 0.1), p.y - (i == 2 ? 5.3 : 0.1));
						[line appendFormat:@" %ld,%ld", (long)[m tileColumnIndexFromPosition:q], (long)[m tileRowIndexFromPosition:q]];
					}
				}
				P(@"%@", line);
			}
			P(@"far: %ld %ld, %ld %ld", (long)[m tileColumnIndexFromPosition:CGPointMake(-300, -300)], (long)[m tileRowIndexFromPosition:CGPointMake(-300, -300)], (long)[m tileColumnIndexFromPosition:CGPointMake(300.3, 311.7)],
			    (long)[m tileRowIndexFromPosition:CGPointMake(300.3, 311.7)]);
		}
}

/* --- rules --- */

static SKTileGroup *ruled(NSString *name, const NSUInteger *masks, int count)
{
	NSMutableArray *rules = [NSMutableArray array];
	for (int i = 0; i < count; i++) [rules addObject:[SKTileGroupRule tileGroupRuleWithAdjacency:masks[i] tileDefinitions:@[ tile([NSString stringWithFormat:@"%lx", masks[i]]) ]]];
	SKTileGroup *g = [SKTileGroup tileGroupWithRules:rules];
	g.name = name;
	return g;
}

static uint32_t seed;
static uint32_t next(uint32_t below) { return ((seed = seed * 1103515245 + 12345) >> 16) % below; }

static void rules(void)
{
	P(@"== rules");
	const NSUInteger square[] = { SKTileAdjacencyAll, SKTileAdjacencyUpEdge, SKTileAdjacencyUpperRightEdge, SKTileAdjacencyRightEdge, SKTileAdjacencyLowerRightEdge, SKTileAdjacencyDownEdge, SKTileAdjacencyLowerLeftEdge,
		SKTileAdjacencyLeftEdge, SKTileAdjacencyUpperLeftEdge, SKTileAdjacencyUpperRightCorner, SKTileAdjacencyLowerRightCorner, SKTileAdjacencyLowerLeftCorner, SKTileAdjacencyUpperLeftCorner };
	NSUInteger all[64];
	for (NSUInteger i = 0; i < 64; i++) all[i] = 63 - i;
	for (NSUInteger type = 0; type < 4; type++) {
		SKTileGroup *g = type < 2 ? ruled(@"g", square, 13) : ruled(@"g", all, 64), *h = type < 2 ? ruled(@"h", square, 9) : ruled(@"h", all + 1, 40), *p = group(@"p");
		for (int base = 0; base < 2; base++) {
			SKTileSet *s = [SKTileSet tileSetWithTileGroups:@[ g, h, p ] tileSetType:type];
			if (base) s.defaultTileGroup = p;
			SKTileMapNode *m = [SKTileMapNode tileMapNodeWithTileSet:s columns:8 rows:7 tileSize:CGSizeMake(20, 16)];
			[m setTileGroup:g forColumn:3 row:3];
			show([NSString stringWithFormat:@"type %lu, default %d: one", type, base], m);
			[m setTileGroup:g forColumn:4 row:4];
			show(@"and beside it", m);
			[m setTileGroup:nil forColumn:3 row:3];
			show(@"one taken away", m);
			[m setTileGroup:h forColumn:0 row:0];
			show(@"one in the corner", m);
			[m fillWithTileGroup:g];
			[m setTileGroup:p forColumn:5 row:2];
			show(@"a hole", m);
			seed = (uint32_t)type * 7 + 1;
			for (int i = 0; i < 40; i++) {
				uint32_t which = next(5), column = next(8), row = next(7);
				[m setTileGroup:which == 0 ? nil : which == 1 ? p : which == 2 ? h : g forColumn:column row:row];
				if (i % 10 == 9) show([NSString stringWithFormat:@"%d changes", i + 1], m);
			}
		}
	}
	SKTileDefinition *often = tile(@"often"), *never = tile(@"never");
	never.placementWeight = 0;
	SKTileGroup *g = [SKTileGroup tileGroupWithRules:@[ [SKTileGroupRule tileGroupRuleWithAdjacency:SKTileAdjacencyAll tileDefinitions:@[ never, often, never ]] ]];
	g.name = @"g";
	SKTileMapNode *m = [SKTileMapNode tileMapNodeWithTileSet:[SKTileSet tileSetWithTileGroups:@[ g ]] columns:6 rows:2 tileSize:CGSizeMake(4, 4) fillWithTileGroup:g];
	show(@"weights", m);
}

/* --- pictures --- */

static SKTileMapNode *aside(SKTileMapNode *m)
{
	m.position = CGPointMake(2.2, 2.7);
	return m;
}

static void picture(NSString *what, SKNode *node, int w, int h, int step)
{
	SKTexture *t = [view textureFromNode:node crop:CGRectMake(-w / 2, -h / 2, w, h)];
	CGImageRef image = t.CGImage;
	int width = (int)CGImageGetWidth(image), height = (int)CGImageGetHeight(image), scale = width / w;
	uint8_t *d = calloc((size_t)(width * height), 4);
	CGColorSpaceRef space = CGImageGetColorSpace(image), own = space ? CGColorSpaceRetain(space) : CGColorSpaceCreateDeviceRGB();
	CGContextRef c = CGBitmapContextCreate(d, (size_t)width, (size_t)height, 8, (size_t)width * 4, own, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
	CGContextDrawImage(c, CGRectMake(0, 0, width, height), image);
	P(@"%@:", what);
	for (int y = step / 2; y < h; y += step) {
		NSMutableString *line = [NSMutableString string];
		for (int x = step / 2; x < w; x += step) {
			uint8_t *p = d + ((y * scale + scale / 2) * width + x * scale + scale / 2) * 4;
			if (p[3]) [line appendFormat:@" %x%x%x%x", p[0] / 17, p[1] / 17, p[2] / 17, p[3] / 17];
			else [line appendString:@" ...."];
		}
		P(@"%@", line);
	}
	free(d);
	CGContextRelease(c);
	CGColorSpaceRelease(own);
	CGImageRelease(image);
}

static SKTileMapNode *one(SKTileDefinition *d, CGFloat w, CGFloat h)
{
	SKTileGroup *g = [SKTileGroup tileGroupWithTileDefinition:d];
	return [SKTileMapNode tileMapNodeWithTileSet:[SKTileSet tileSetWithTileGroups:@[ g ]] columns:1 rows:1 tileSize:CGSizeMake(w, h) fillWithTileGroup:g];
}

static void pictures(void)
{
	P(@"== pictures");
	for (NSUInteger turn = 0; turn < 4; turn++)
		for (int flip = 0; flip < 4; flip++) {
			SKTileDefinition *d = [SKTileDefinition tileDefinitionWithTexture:quarters(12, 8)];
			d.rotation = turn;
			d.flipHorizontally = flip & 1;
			d.flipVertically = flip >> 1;
			picture([NSString stringWithFormat:@"turned %lu, mirrored %d", turn, flip], one(d, 12, 8), 16, 16, 4);
		}
	picture(@"a larger place", one([SKTileDefinition tileDefinitionWithTexture:quarters(12, 8)], 16, 16), 16, 16, 2);
	picture(@"a smaller place", one([SKTileDefinition tileDefinitionWithTexture:quarters(12, 8)], 4, 4), 16, 16, 2);
	picture(@"a smaller tile", one([SKTileDefinition tileDefinitionWithTexture:quarters(12, 8) size:CGSizeMake(4, 4)], 12, 8), 16, 16, 2);
	SKTileMapNode *m = one([SKTileDefinition tileDefinitionWithTexture:plain(8, 8, 255, 255, 255, 128)], 8, 8);
	m.color = NSColor.redColor;
	picture(@"white", m, 8, 8, 8);
	m = one([SKTileDefinition tileDefinitionWithTexture:plain(8, 8, 255, 255, 255, 128)], 8, 8);
	m.color = NSColor.redColor;
	m.colorBlendFactor = 0.5;
	picture(@"half red", m, 8, 8, 8);
	m = one([SKTileDefinition tileDefinitionWithTexture:plain(8, 8, 255, 255, 255, 128)], 8, 8);
	m.color = [NSColor colorWithDeviceRed:1 green:0 blue:0 alpha:0.5];
	m.colorBlendFactor = 1;
	m.anchorPoint = CGPointZero;
	picture(@"red, from the corner", m, 16, 16, 4);
	/* (a little to the side, so that no border is where a pixel is read, whatever the screen's scale;
	 * with several textures, which is on top changes from run to run on macOS) */
	for (NSUInteger type = 0; type < 4; type++) {
		SKTileGroup *g = [SKTileGroup tileGroupWithTileDefinition:[SKTileDefinition tileDefinitionWithTexture:quarters(60, 60)]];
		SKTileSet *s = [SKTileSet tileSetWithTileGroups:@[ g ] tileSetType:type];
		SKTileMapNode *m = [SKTileMapNode tileMapNodeWithTileSet:s columns:2 rows:2 tileSize:CGSizeMake(40, 40) fillWithTileGroup:g];
		picture([NSString stringWithFormat:@"over each other, type %lu", type], aside(m), 160, 160, 10);
		for (NSUInteger i = 0; i < 2; i++) {
			m = [SKTileMapNode tileMapNodeWithTileSet:s columns:2 rows:2 tileSize:CGSizeMake(40, 40) fillWithTileGroup:g];
			[m setTileGroup:nil forColumn:i row:0];
			[m setTileGroup:nil forColumn:1 - i row:1];
			picture(@"two of them", aside(m), 160, 160, 10);
			m = [SKTileMapNode tileMapNodeWithTileSet:s columns:2 rows:2 tileSize:CGSizeMake(40, 40) fillWithTileGroup:g];
			[m setTileGroup:nil forColumn:i row:0];
			picture(@"three of them", aside(m), 160, 160, 10);
		}
	}
}

/* --- archives --- */

static void archives(void)
{
	P(@"== archives");
	SKTileGroup *a = group(@"a"), *b = group(@"b");
	SKTileDefinition *d = b.rules[0].tileDefinitions[0];
	d.rotation = 3;
	d.flipVertically = YES;
	d.placementWeight = 5;
	d.userData = [@{ @"key" : @7 } mutableCopy];
	b.rules[0].name = @"rule";
	SKTileSet *s = [SKTileSet tileSetWithTileGroups:@[ a, b ] tileSetType:SKTileSetTypeHexagonalFlat];
	s.name = @"set";
	s.defaultTileGroup = a;
	SKTileMapNode *m = [SKTileMapNode tileMapNodeWithTileSet:s columns:3 rows:2 tileSize:CGSizeMake(10, 20) tileGroupLayout:@[ a, b, [SKTileGroup emptyTileGroup], b, b, a ]];
	m.name = @"map";
	m.color = NSColor.greenColor;
	m.colorBlendFactor = 0.25;
	m.blendMode = SKBlendModeAdd;
	m.anchorPoint = CGPointMake(0, 1);
	m.enableAutomapping = NO;
	NSError *error = nil;
	NSData *data = [NSKeyedArchiver archivedDataWithRootObject:m requiringSecureCoding:YES error:&error];
	/* (with a path, the archive is kept there, or read from there, to try the other's) */
	NSString *path = NSProcessInfo.processInfo.arguments.count > 2 ? NSProcessInfo.processInfo.arguments[2] : nil;
	if (path && [NSProcessInfo.processInfo.arguments[1] isEqual:@"write"]) [data writeToFile:path atomically:YES];
	else if (path) data = [NSData dataWithContentsOfFile:path];
	SKTileMapNode *n = [NSKeyedUnarchiver unarchivedObjectOfClass:SKTileMapNode.class fromData:data error:&error];
	if (n == nil) {
		P(@"%@", error);
		return;
	}
	show(n.name, n);
	P(@"%@, blend %ld, anchor %.2f %.2f, automapping %d, tiles %@, all %@", n.color, (long)n.blendMode, n.anchorPoint.x, n.anchorPoint.y, n.enableAutomapping, size(n.tileSize), size(n.mapSize));
	P(@"%@, type %lu, default is the first %d, %@", n.tileSet.name, n.tileSet.type, n.tileSet.defaultTileGroup == n.tileSet.tileGroups[0], size(n.tileSet.defaultTileSize));
	d = n.tileSet.tileGroups[1].rules[0].tileDefinitions[0];
	P(@"%@, %lu, %d %d, weight %lu, %@, %lu texture, for %lu", n.tileSet.tileGroups[1].rules[0].name, d.rotation, d.flipVertically, d.flipHorizontally, d.placementWeight, d.userData[@"key"], d.textures.count, n.tileSet.tileGroups[1].rules[0].adjacency);
	NSURL *file = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:[NSUUID.UUID.UUIDString stringByAppendingPathExtension:@"sks"]]];
	[[NSKeyedArchiver archivedDataWithRootObject:s requiringSecureCoding:YES error:&error] writeToURL:file atomically:YES];
	P(@"from a file: %@", [SKTileSet tileSetFromURL:file].name);
	[NSFileManager.defaultManager removeItemAtURL:file error:NULL];
}

int main(void)
{
	@autoreleasepool {
		setvbuf(stdout, NULL, _IOLBF, 0);
		view = [[SKView alloc] initWithFrame:NSMakeRect(0, 0, 400, 400)];
		settings();
		places();
		rules();
		pictures();
		archives();
	}
	return 0;
}
