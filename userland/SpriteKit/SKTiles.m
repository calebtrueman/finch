/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Tiles: their definitions, groups, rules and sets, and the maps made of them. */
#import "SK_Finch.h"

/* --- definitions --- */

@implementation SKTileDefinition {
	NSArray<SKTexture *> *_textures, *_normalTextures;
	NSUInteger _orientation; /* quarter turns, 4 if upside down, 8 if mirrored */
}
@synthesize userData = _userData, name = _name, size = _size, timePerFrame = _timePerFrame, placementWeight = _placementWeight;

+ (BOOL)supportsSecureCoding { return YES; }

+ (instancetype)tileDefinitionWithTexture:(SKTexture *)texture { return [[self alloc] initWithTexture:texture]; }
+ (instancetype)tileDefinitionWithTexture:(SKTexture *)texture size:(CGSize)size { return [[self alloc] initWithTexture:texture size:size]; }
+ (instancetype)tileDefinitionWithTexture:(SKTexture *)texture normalTexture:(SKTexture *)normal size:(CGSize)size { return [[self alloc] initWithTexture:texture normalTexture:normal size:size]; }
+ (instancetype)tileDefinitionWithTextures:(NSArray<SKTexture *> *)textures size:(CGSize)size timePerFrame:(CGFloat)time { return [[self alloc] initWithTextures:textures size:size timePerFrame:time]; }
+ (instancetype)tileDefinitionWithTextures:(NSArray<SKTexture *> *)textures normalTextures:(NSArray<SKTexture *> *)normals size:(CGSize)size timePerFrame:(CGFloat)time
{
	return [[self alloc] initWithTextures:textures normalTextures:normals size:size timePerFrame:time];
}

- (instancetype)initWithTextures:(NSArray<SKTexture *> *)textures normalTextures:(NSArray<SKTexture *> *)normals size:(CGSize)size timePerFrame:(CGFloat)time
{
	if ((self = [super init])) {
		_textures = [textures copy] ?: @[];
		_normalTextures = [normals copy] ?: @[];
		_size = size;
		_timePerFrame = time;
		_placementWeight = 1;
	}
	return self;
}
- (instancetype)init { return [self initWithTextures:@[] normalTextures:@[] size:CGSizeZero timePerFrame:0]; }
- (instancetype)initWithTextures:(NSArray<SKTexture *> *)textures size:(CGSize)size timePerFrame:(CGFloat)time { return [self initWithTextures:textures normalTextures:@[] size:size timePerFrame:time]; }
- (instancetype)initWithTexture:(SKTexture *)texture normalTexture:(SKTexture *)normal size:(CGSize)size
{
	return [self initWithTextures:texture ? @[ texture ] : @[] normalTextures:normal ? @[ normal ] : @[] size:size timePerFrame:0];
}
- (instancetype)initWithTexture:(SKTexture *)texture size:(CGSize)size { return [self initWithTexture:texture normalTexture:(SKTexture *_Nonnull)nil size:size]; }
- (instancetype)initWithTexture:(SKTexture *)texture { return [self initWithTexture:texture normalTexture:(SKTexture *_Nonnull)nil size:texture.size]; }

- (void)encodeWithCoder:(NSCoder *)c
{
	[c encodeObject:[_textures mutableCopy] forKey:@"_textures"];
	[c encodeObject:[_normalTextures mutableCopy] forKey:@"_normals"];
	[c encodeObject:_userData forKey:@"_userData"];
	[c encodeObject:_name forKey:@"_name"];
	[c encodeDouble:_size.width forKey:@"_width"];
	[c encodeDouble:_size.height forKey:@"_height"];
	[c encodeDouble:_timePerFrame forKey:@"_timePerFrame"];
	[c encodeInteger:(NSInteger)_placementWeight forKey:@"_placementWeight"];
	[c encodeInteger:(NSInteger)_orientation forKey:@"_orientation"];
}

static NSArray *objects(NSCoder *c, NSString *key, Class class)
{
	NSArray *a = [c decodeObjectOfClasses:[NSSet setWithObjects:NSArray.class, class, nil] forKey:key];
	if (![a isKindOfClass:NSArray.class]) return @[];
	return [a filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^(id o, NSDictionary *bindings) { return [o isKindOfClass:class]; }]];
}

- (instancetype)initWithCoder:(NSCoder *)c
{
	CGSize size = { [c decodeDoubleForKey:@"_width"], [c decodeDoubleForKey:@"_height"] };
	if ((self = [self initWithTextures:objects(c, @"_textures", SKTexture.class) normalTextures:objects(c, @"_normals", SKTexture.class) size:size timePerFrame:[c decodeDoubleForKey:@"_timePerFrame"]])) {
		_name = [[c decodeObjectOfClass:NSString.class forKey:@"_name"] copy];
		NSSet *plain = [NSSet setWithObjects:NSDictionary.class, NSArray.class, NSString.class, NSNumber.class, NSData.class, NSDate.class, NSValue.class, NSColor.class, nil];
		_userData = [[c decodeObjectOfClasses:plain forKey:@"_userData"] mutableCopy];
		if ([c containsValueForKey:@"_placementWeight"]) _placementWeight = (NSUInteger)MAX(0, [c decodeIntegerForKey:@"_placementWeight"]);
		_orientation = (NSUInteger)[c decodeIntegerForKey:@"_orientation"] & 15;
	}
	return self;
}

- (id)copyWithZone:(NSZone *)zone
{
	SKTileDefinition *d = [[self.class allocWithZone:zone] initWithTextures:_textures normalTextures:_normalTextures size:_size timePerFrame:_timePerFrame];
	d->_name = _name;
	d->_userData = [_userData mutableCopy];
	d->_placementWeight = _placementWeight;
	d->_orientation = _orientation;
	return d;
}

- (NSArray<SKTexture *> *)textures { return _textures; }
- (void)setTextures:(NSArray<SKTexture *> *)textures { _textures = [textures copy] ?: @[]; }
- (NSArray<SKTexture *> *)normalTextures { return _normalTextures; }
- (void)setNormalTextures:(NSArray<SKTexture *> *)textures { _normalTextures = [textures copy] ?: @[]; }
- (SKTileDefinitionRotation)rotation { return _orientation & 3; }
- (void)setRotation:(SKTileDefinitionRotation)r { _orientation = (_orientation & ~(NSUInteger)3) | (r & 3); }
- (BOOL)flipVertically { return (_orientation & 4) != 0; }
- (void)setFlipVertically:(BOOL)flip { _orientation = flip ? _orientation | 4 : _orientation & ~(NSUInteger)4; }
- (BOOL)flipHorizontally { return (_orientation & 8) != 0; }
- (void)setFlipHorizontally:(BOOL)flip { _orientation = flip ? _orientation | 8 : _orientation & ~(NSUInteger)8; }

- (SKTexture *)_textureAt:(double)time
{
	NSUInteger n = _textures.count;
	if (n < 2 || !(_timePerFrame > 0)) return _textures.firstObject;
	return _textures[(NSUInteger)fmod(floor(time / _timePerFrame), n)];
}

/* From the unit square of the texture to that of the tile: turned to the left, then mirrored. */
- (CGAffineTransform)_unit
{
	static const CGAffineTransform turns[4] = { { 1, 0, 0, 1, 0, 0 }, { 0, 1, -1, 0, 1, 0 }, { -1, 0, 0, -1, 1, 1 }, { 0, -1, 1, 0, 0, 1 } };
	CGAffineTransform t = turns[_orientation & 3];
	if (_orientation & 4) t = CGAffineTransformConcat(t, (CGAffineTransform){ 1, 0, 0, -1, 0, 1 });
	if (_orientation & 8) t = CGAffineTransformConcat(t, (CGAffineTransform){ -1, 0, 0, 1, 1, 0 });
	return t;
}
@end

/* --- rules and groups --- */

@implementation SKTileGroupRule {
	NSArray<SKTileDefinition *> *_tileDefinitions;
}
@synthesize adjacency = _adjacency, name = _name;

+ (BOOL)supportsSecureCoding { return YES; }
+ (instancetype)tileGroupRuleWithAdjacency:(SKTileAdjacencyMask)adjacency tileDefinitions:(NSArray<SKTileDefinition *> *)definitions { return [[self alloc] initWithAdjacency:adjacency tileDefinitions:definitions]; }
- (instancetype)initWithAdjacency:(SKTileAdjacencyMask)adjacency tileDefinitions:(NSArray<SKTileDefinition *> *)definitions
{
	if ((self = [super init])) {
		_adjacency = adjacency;
		_tileDefinitions = [definitions copy];
	}
	return self;
}
- (void)encodeWithCoder:(NSCoder *)c
{
	[c encodeInteger:(NSInteger)_adjacency forKey:@"_adjacency"];
	[c encodeObject:[_tileDefinitions mutableCopy] forKey:@"_tileDefinitions"];
	[c encodeObject:_name forKey:@"_name"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
	if ((self = [self initWithAdjacency:(NSUInteger)[c decodeIntegerForKey:@"_adjacency"] tileDefinitions:objects(c, @"_tileDefinitions", SKTileDefinition.class)])) _name = [[c decodeObjectOfClass:NSString.class forKey:@"_name"] copy];
	return self;
}
- (id)copyWithZone:(NSZone *)zone
{
	SKTileGroupRule *r = [[self.class allocWithZone:zone] initWithAdjacency:_adjacency tileDefinitions:_tileDefinitions];
	r->_name = _name;
	return r;
}
- (NSArray<SKTileDefinition *> *)tileDefinitions { return _tileDefinitions; }
- (void)setTileDefinitions:(NSArray<SKTileDefinition *> *)definitions { _tileDefinitions = [definitions copy]; }
@end

@implementation SKTileGroup {
	NSArray<SKTileGroupRule *> *_rules;
	NSInteger _type; /* 1: all tiles are the first rule's; only archives have it */
}
@synthesize name = _name;

+ (BOOL)supportsSecureCoding { return YES; }
+ (instancetype)tileGroupWithTileDefinition:(SKTileDefinition *)definition { return [[self alloc] initWithTileDefinition:definition]; }
+ (instancetype)tileGroupWithRules:(NSArray<SKTileGroupRule *> *)rules { return [[self alloc] initWithRules:rules]; }
+ (instancetype)emptyTileGroup { return [[self alloc] initWithRules:@[]]; }
- (instancetype)initWithTileDefinition:(SKTileDefinition *)definition
{
	return [self initWithRules:@[ [SKTileGroupRule tileGroupRuleWithAdjacency:SKTileAdjacencyAll tileDefinitions:definition ? @[ definition ] : @[]] ]];
}
- (instancetype)initWithRules:(NSArray<SKTileGroupRule *> *)rules
{
	if ((self = [super init])) _rules = [rules copy] ?: @[];
	return self;
}
- (void)encodeWithCoder:(NSCoder *)c
{
	[c encodeObject:[_rules mutableCopy] forKey:@"_rules"];
	[c encodeObject:_name forKey:@"_name"];
	[c encodeInteger:_type forKey:@"_type"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
	if ((self = [self initWithRules:objects(c, @"_rules", SKTileGroupRule.class)])) {
		_name = [[c decodeObjectOfClass:NSString.class forKey:@"_name"] copy];
		_type = [c decodeIntegerForKey:@"_type"];
	}
	return self;
}
- (id)copyWithZone:(NSZone *)zone
{
	SKTileGroup *g = [[self.class allocWithZone:zone] initWithRules:_rules];
	g->_name = _name;
	g->_type = _type;
	return g;
}
- (NSArray<SKTileGroupRule *> *)rules { return _rules; }
- (void)setRules:(NSArray<SKTileGroupRule *> *)rules { _rules = [rules copy] ?: @[]; }
- (BOOL)_isPlain { return _type == 1 || _rules.count == 1; }

/* The tiles for one whose neighbours in the mask are of this group. On squares, a corner that
 * a rule has must be there, and one that it doesn't have may be. */
- (NSArray<SKTileDefinition *> *)_definitionsBeside:(NSUInteger)mask type:(SKTileSetType)type
{
	for (SKTileGroupRule *r in _rules) {
		NSUInteger wanted = r.adjacency;
		if (type <= SKTileSetTypeIsometric ? ((mask ^ wanted) & 0x55) == 0 && (wanted & ~mask & 0xaa) == 0 : mask == wanted) return r.tileDefinitions;
	}
	return nil;
}
@end

/* --- sets --- */

@implementation SKTileSet {
	NSArray<SKTileGroup *> *_tileGroups;
	NSArray<SKTileDefinition *> *_definitions; /* of all rules, each once; a map's tiles are numbers in it */
	SKTileGroup *_defaultTileGroup;
}
@synthesize name = _name, type = _type, defaultTileSize = _defaultTileSize;

+ (BOOL)supportsSecureCoding { return YES; }
+ (instancetype)tileSetWithTileGroups:(NSArray<SKTileGroup *> *)groups { return [[self alloc] initWithTileGroups:groups]; }
+ (instancetype)tileSetWithTileGroups:(NSArray<SKTileGroup *> *)groups tileSetType:(SKTileSetType)type { return [[self alloc] initWithTileGroups:groups tileSetType:type]; }
- (instancetype)initWithTileGroups:(NSArray<SKTileGroup *> *)groups { return [self initWithTileGroups:groups tileSetType:SKTileSetTypeGrid]; }
- (instancetype)init { return [self initWithTileGroups:@[] tileSetType:SKTileSetTypeGrid]; }
- (instancetype)initWithTileGroups:(NSArray<SKTileGroup *> *)groups tileSetType:(SKTileSetType)type
{
	if ((self = [super init])) {
		_type = type;
		self.tileGroups = groups;
		_defaultTileSize = _tileGroups.firstObject.rules.firstObject.tileDefinitions.firstObject.size;
	}
	return self;
}

/* The sets in an archive of one or of a list. */
+ (NSArray<SKTileSet *> *)_setsInFile:(NSString *)path
{
	NSData *data = [NSData dataWithContentsOfFile:path];
	NSKeyedUnarchiver *u = data ? [[NSKeyedUnarchiver alloc] initForReadingFromData:data error:NULL] : nil;
	id root = [u decodeObjectOfClasses:[NSSet setWithObjects:NSArray.class, SKTileSet.class, nil] forKey:NSKeyedArchiveRootObjectKey];
	[u finishDecoding];
	NSMutableArray *sets = [NSMutableArray array];
	for (id s in [root isKindOfClass:NSArray.class] ? root : root ? @[ root ] : @[])
		if ([s isKindOfClass:SKTileSet.class]) [sets addObject:s];
	return sets;
}

/* Looked for in the app's .sks files, and kept. */
+ (instancetype)tileSetNamed:(NSString *)name
{
	if (name.length == 0) return nil;
	static NSMutableDictionary<NSString *, SKTileSet *> *known;
	@synchronized(SKTileSet.class) {
		if (known[name]) return known[name];
		if (known == nil) known = [NSMutableDictionary dictionary];
		NSString *folder = NSBundle.mainBundle.resourcePath;
		for (NSString *file in [NSFileManager.defaultManager enumeratorAtPath:folder ?: @""]) {
			if (![file.pathExtension isEqualToString:@"sks"]) continue;
			for (SKTileSet *s in [self _setsInFile:[folder stringByAppendingPathComponent:file]])
				if (s.name && known[s.name] == nil) known[s.name] = s;
			if (known[name]) return known[name];
		}
	}
	return nil;
}
/* (a file with one; those that Xcode makes have a list, which macOS doesn't take here either) */
+ (instancetype)tileSetFromURL:(NSURL *)url
{
	NSData *data = url ? [NSData dataWithContentsOfURL:url] : nil;
	id set = data ? [NSKeyedUnarchiver unarchivedObjectOfClass:SKTileSet.class fromData:data error:NULL] : nil;
	return [set isKindOfClass:SKTileSet.class] ? set : nil;
}

- (void)encodeWithCoder:(NSCoder *)c
{
	[c encodeObject:[_tileGroups mutableCopy] forKey:@"_groups"];
	[c encodeObject:_name forKey:@"_name"];
	[c encodeInteger:(NSInteger)_type forKey:@"_type"];
	[c encodeObject:_defaultTileGroup forKey:@"_defaultTileGroup"];
	[c encodeDouble:_defaultTileSize.width forKey:@"_defaultTileSize.width"];
	[c encodeDouble:_defaultTileSize.height forKey:@"_defaultTileSize.height"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
	if ((self = [self initWithTileGroups:objects(c, @"_groups", SKTileGroup.class) tileSetType:(NSUInteger)[c decodeIntegerForKey:@"_type"]])) {
		_name = [[c decodeObjectOfClass:NSString.class forKey:@"_name"] copy];
		self.defaultTileGroup = [c decodeObjectOfClass:SKTileGroup.class forKey:@"_defaultTileGroup"];
		_defaultTileSize = CGSizeMake([c decodeDoubleForKey:@"_defaultTileSize.width"], [c decodeDoubleForKey:@"_defaultTileSize.height"]);
	}
	return self;
}
- (id)copyWithZone:(NSZone *)zone
{
	SKTileSet *s = [[self.class allocWithZone:zone] initWithTileGroups:_tileGroups tileSetType:_type];
	s->_name = _name;
	s->_defaultTileGroup = _defaultTileGroup;
	s->_defaultTileSize = _defaultTileSize;
	s->_definitions = _definitions;
	return s;
}

- (NSArray<SKTileGroup *> *)tileGroups { return _tileGroups; }
- (void)setTileGroups:(NSArray<SKTileGroup *> *)groups
{
	_tileGroups = [groups copy] ?: @[];
	NSMutableOrderedSet *all = [NSMutableOrderedSet orderedSet];
	for (SKTileGroup *g in _tileGroups)
		for (SKTileGroupRule *r in g.rules) [all addObjectsFromArray:r.tileDefinitions ?: @[]];
	_definitions = all.array;
}
- (SKTileGroup *)defaultTileGroup { return _defaultTileGroup; }
- (void)setDefaultTileGroup:(SKTileGroup *)group { _defaultTileGroup = group && [_tileGroups containsObject:group] ? group : nil; }
- (NSArray<SKTileDefinition *> *)_definitions { return _definitions; }
@end

/* --- maps --- */

/* A tile is a number: that of its group in the high half and of its definition in the low half. */
enum : uint32_t { NoGroup = 0x7fff, NoDefinition = 0xffff, Nothing = 0x7fffffff };
static inline uint32_t group(uint32_t tile) { return tile >> 16 & 0x7fff; }
static inline uint32_t definition(uint32_t tile) { return tile & 0xffff; }

/* The neighbours in the order of the masks' bits; those of hexagons depend on whether the column or row is odd. */
typedef struct { int8_t x, y; } Step;
static const Step squares[8] = { { 0, 1 }, { 1, 1 }, { 1, 0 }, { 1, -1 }, { 0, -1 }, { -1, -1 }, { -1, 0 }, { -1, 1 } };
static const Step flat[2][6] = { { { 0, 1 }, { 1, 0 }, { 1, -1 }, { 0, -1 }, { -1, -1 }, { -1, 0 } }, { { 0, 1 }, { 1, 1 }, { 1, 0 }, { 0, -1 }, { -1, 0 }, { -1, 1 } } };
static const Step pointy[2][6] = { { { -1, 1 }, { 0, 1 }, { 1, 0 }, { 0, -1 }, { -1, -1 }, { -1, 0 } }, { { 0, 1 }, { 1, 1 }, { 1, 0 }, { 1, -1 }, { 0, -1 }, { -1, 0 } } };

@implementation SKTileMapNode {
	uint32_t *_tiles; /* rows from below, each from the left */
	NSUInteger _columns, _rows;
	SKTileSet *_tileSet;
	NSString *_tileSetName; /* only archives have it */
	CGSize _tileSize;
	simd_float2 _size;
	float _side; /* of a hexagon */
	SKTileSetType _shape;
	SKRGBA _rgba;
	double _seen, _shown; /* the scene's time, and how long the tiles have been moving */
}
@dynamic shader, attributeValues, lightingBitMask;
@synthesize colorBlendFactor = _colorBlendFactor, blendMode = _blendMode, anchorPoint = _anchorPoint, enableAutomapping = _enableAutomapping;

+ (instancetype)tileMapNodeWithTileSet:(SKTileSet *)set columns:(NSUInteger)columns rows:(NSUInteger)rows tileSize:(CGSize)size { return [[self alloc] initWithTileSet:set columns:columns rows:rows tileSize:size]; }
+ (instancetype)tileMapNodeWithTileSet:(SKTileSet *)set columns:(NSUInteger)columns rows:(NSUInteger)rows tileSize:(CGSize)size fillWithTileGroup:(SKTileGroup *)group
{
	return [[self alloc] initWithTileSet:set columns:columns rows:rows tileSize:size fillWithTileGroup:group];
}
+ (instancetype)tileMapNodeWithTileSet:(SKTileSet *)set columns:(NSUInteger)columns rows:(NSUInteger)rows tileSize:(CGSize)size tileGroupLayout:(NSArray<SKTileGroup *> *)layout
{
	return [[self alloc] initWithTileSet:set columns:columns rows:rows tileSize:size tileGroupLayout:layout];
}

- (void)_defaults
{
	_rgba = (SKRGBA){ 1, 1, 1, 1 };
	_anchorPoint = CGPointMake(0.5, 0.5);
	_enableAutomapping = YES;
	_seen = NAN;
}

- (instancetype)init
{
	if ((self = [super init])) {
		[self _defaults];
		_name = @"Default Tile Map";
	}
	return self;
}
- (instancetype)initWithTileSet:(SKTileSet *)set columns:(NSUInteger)columns rows:(NSUInteger)rows tileSize:(CGSize)size
{
	if ((self = [self init])) {
		_tileSet = set;
		_tileSize = size;
		[self _resize:columns rows:rows];
	}
	return self;
}
- (instancetype)initWithTileSet:(SKTileSet *)set columns:(NSUInteger)columns rows:(NSUInteger)rows tileSize:(CGSize)size fillWithTileGroup:(SKTileGroup *)group
{
	if ((self = [self initWithTileSet:set columns:columns rows:rows tileSize:size])) [self fillWithTileGroup:group];
	return self;
}
- (instancetype)initWithTileSet:(SKTileSet *)set columns:(NSUInteger)columns rows:(NSUInteger)rows tileSize:(CGSize)size tileGroupLayout:(NSArray<SKTileGroup *> *)layout
{
	if ((self = [self initWithTileSet:set columns:columns rows:rows tileSize:size])) {
		NSUInteger n = MIN(_columns * _rows, layout.count);
		for (NSUInteger i = 0; i < n; i++) _tiles[i] = [self _tileOf:layout[i] definition:nil];
		[self _mapAll];
	}
	return self;
}
- (void)dealloc { free(_tiles); }

/* --- archives and copies --- */

- (void)encodeWithCoder:(NSCoder *)c
{
	[super encodeWithCoder:c];
	[c encodeObject:_tileSet forKey:@"_tileSet"];
	[c encodeObject:_tileSetName forKey:@"_tileSetName"];
	[c encodeInteger:(NSInteger)_columns forKey:@"_currentColumns"];
	[c encodeInteger:(NSInteger)_rows forKey:@"_currentRows"];
	[c encodeDouble:_tileSize.width forKey:@"_tileWidth"];
	[c encodeDouble:_tileSize.height forKey:@"_tileHeight"];
	[c encodeBytes:(const uint8_t *)_tiles length:_columns * _rows * sizeof(uint32_t) forKey:@"_rawTiles"];
	SKEncodeRGBA(c, _rgba, @"_baseColor");
	[c encodeObject:@(_colorBlendFactor) forKey:@"_colorMix"];
	[c encodeObject:@(_blendMode) forKey:@"_blendMode"];
	[c encodeObject:[NSValue valueWithPoint:_anchorPoint] forKey:@"_anchorPoint"];
	[c encodeBool:_enableAutomapping forKey:@"_enableAutomapping"];
}

- (instancetype)initWithCoder:(NSCoder *)c
{
	if ((self = [super initWithCoder:c])) {
		[self _defaults];
		_tileSetName = [[c decodeObjectOfClass:NSString.class forKey:@"_tileSetName"] copy];
		if (_tileSetName) _tileSet = [SKTileSet tileSetNamed:_tileSetName];
		if (_tileSet == nil) _tileSet = [c decodeObjectOfClass:SKTileSet.class forKey:@"_tileSet"];
		_tileSize = CGSizeMake([c decodeDoubleForKey:@"_tileWidth"], [c decodeDoubleForKey:@"_tileHeight"]);
		_rgba = SKDecodeRGBA(c, @"_baseColor", _rgba);
		self.colorBlendFactor = SKDecodeNumber(c, @"_colorMix", 0);
		_blendMode = (NSInteger)SKDecodeNumber(c, @"_blendMode", 0);
		_anchorPoint = SKDecodePoint(c, @"_anchorPoint", _anchorPoint);
		if ([c containsValueForKey:@"_enableAutomapping"]) _enableAutomapping = [c decodeBoolForKey:@"_enableAutomapping"];
		NSInteger columns = [c decodeIntegerForKey:@"_currentColumns"], rows = [c decodeIntegerForKey:@"_currentRows"];
		NSUInteger length = 0;
		const uint8_t *tiles = [c decodeBytesForKey:@"_rawTiles" returnedLength:&length];
		/* (only as many as there are tiles for) */
		size_t bytes;
		BOOL fits = columns >= 0 && rows >= 0 && !__builtin_mul_overflow((size_t)columns, (size_t)rows, &bytes) && !__builtin_mul_overflow(bytes, sizeof(uint32_t), &bytes) && bytes == length;
		[self _resize:fits ? (NSUInteger)columns : 0 rows:fits ? (NSUInteger)rows : 0];
		if (fits && length && tiles) memcpy(_tiles, tiles, length);
	}
	return self;
}

- (void)_copyFrom:(SKTileMapNode *)n
{
	[super _copyFrom:n];
	_tileSet = [n->_tileSet copy];
	_tileSetName = n->_tileSetName;
	_tileSize = n->_tileSize;
	_rgba = n->_rgba;
	_colorBlendFactor = n->_colorBlendFactor;
	_blendMode = n->_blendMode;
	_anchorPoint = n->_anchorPoint;
	_enableAutomapping = n->_enableAutomapping;
	[self _resize:n->_columns rows:n->_rows];
	if (_tiles && n->_tiles) memcpy(_tiles, n->_tiles, _columns * _rows * sizeof(uint32_t));
}

- (BOOL)isEqualToNode:(SKTileMapNode *)n
{
	return [super isEqualToNode:n] && n->_columns == _columns && n->_rows == _rows && CGSizeEqualToSize(n->_tileSize, _tileSize) && n->_tileSet == _tileSet &&
	    (_columns * _rows == 0 || memcmp(n->_tiles, _tiles, _columns * _rows * sizeof(uint32_t)) == 0);
}

/* --- settings --- */

- (NSColor *)color { return SKColorFromRGBA(_rgba); }
- (void)setColor:(NSColor *)color { _rgba = SKRGBAFromColor(color); }
- (void)setColorBlendFactor:(CGFloat)f { _colorBlendFactor = f > 0 ? MIN(f, 1) : 0; }
- (void)setAnchorPoint:(CGPoint)p { _anchorPoint = CGPointMake((float)p.x, (float)p.y); }
- (NSUInteger)numberOfColumns { return _columns; }
- (void)setNumberOfColumns:(NSUInteger)n { [self _resize:n rows:_rows]; }
- (NSUInteger)numberOfRows { return _rows; }
- (void)setNumberOfRows:(NSUInteger)n { [self _resize:_columns rows:n]; }
- (CGSize)tileSize { return _tileSize; }
- (void)setTileSize:(CGSize)size
{
	_tileSize = size;
	[self _measure];
}
- (CGSize)mapSize { return CGSizeMake(_size.x, _size.y); }
- (SKTileSet *)tileSet { return _tileSet; }
/* (the tiles get the set's size, as on macOS) */
- (void)setTileSet:(SKTileSet *)set
{
	if (_tileSet == set) return;
	_tileSet = set;
	_tileSize = set.defaultTileSize;
	[self _measure];
	[self _mapAll];
}

- (void)_resize:(NSUInteger)columns rows:(NSUInteger)rows
{
	size_t n = 0, bytes;
	if (__builtin_mul_overflow(columns, rows, &n) || __builtin_mul_overflow(n, sizeof(uint32_t), &bytes) || n > INT32_MAX) [NSException raise:NSInvalidArgumentException format:@"A tile map can't have %lu columns and %lu rows", columns, rows];
	uint32_t *tiles = n ? malloc(bytes) : NULL;
	if (n && tiles == NULL) [NSException raise:NSMallocException format:@"No memory for %lu tiles", n];
	for (NSUInteger y = 0; tiles && y < rows; y++)
		for (NSUInteger x = 0; x < columns; x++) tiles[y * columns + x] = x < _columns && y < _rows ? _tiles[y * _columns + x] : Nothing;
	free(_tiles);
	_tiles = tiles, _columns = columns, _rows = rows;
	[self _measure];
}

/* --- where tiles are --- */

/* A hexagon's shorter size follows from the longer. What macOS takes for the size of a map with an odd number of columns of flat ones (or rows of pointy ones) is short by some; the anchor hangs on it. */
- (void)_measure
{
	_shape = _tileSet.type;
	float w, h, root = 1.73205081f;
	switch (_shape) {
	case SKTileSetTypeIsometric:
		_size = simd_make_float2((float)((_columns + _rows) * _tileSize.width * 0.5), (float)((_columns + _rows) * _tileSize.height * 0.5));
		return;
	case SKTileSetTypeHexagonalFlat:
		_side = (float)_tileSize.width * 0.5f;
		_tileSize.height = _side * root;
		w = floorf(_columns * 0.5f);
		w = (float)_tileSize.width * w + _side * (w - 1) + (_columns & 1 ? 0 : 1.5f * _side);
		_size = simd_make_float2(w, (_rows + 0.5f) * (float)_tileSize.height);
		return;
	case SKTileSetTypeHexagonalPointy:
		_side = (float)_tileSize.height * 0.5f;
		_tileSize.width = _side * root;
		h = floorf(_rows * 0.5f);
		h = (float)_tileSize.height * h + _side * (h - 1) + (_rows & 1 ? 0 : 1.5f * _side);
		_size = simd_make_float2((_columns + 0.5f) * (float)_tileSize.width, h);
		return;
	case SKTileSetTypeGrid: break;
	}
	_size = simd_make_float2((float)(_columns * _tileSize.width), (float)(_rows * _tileSize.height));
}

- (CGPoint)centerOfTileAtColumn:(NSUInteger)column row:(NSUInteger)row
{
	double w = _tileSize.width, h = _tileSize.height, x, y;
	switch (_shape) {
	case SKTileSetTypeIsometric:
		x = (column + row + 1.0) * w / 2;
		y = ((double)_columns + (double)row - (double)column) * h / 2;
		break;
	case SKTileSetTypeHexagonalFlat:
		x = column * (double)_side * 1.5 + w / 2;
		y = (row + (column & 1 ? 1 : 0.5)) * h;
		break;
	case SKTileSetTypeHexagonalPointy:
		x = (column + (row & 1 ? 1 : 0.5)) * w;
		y = row * (double)_side * 1.5 + h / 2;
		break;
	default: x = (column + 0.5) * w, y = (row + 0.5) * h;
	}
	return CGPointMake(x - _anchorPoint.x * _size.x, y - _anchorPoint.y * _size.y);
}

/* The column and row of flat hexagons at a point; of pointy ones with x and y exchanged. Whole points, as macOS counts. */
static void hexagon(float x, float y, float side, float height, int *column, int *row)
{
	float wide = 1.5f * side;
	int c = (int)floorf(x / wide), into = (int)(x - wide * c), odd = c & 1, signedOdd = c < 0 ? -odd : odd;
	y = truncf(y - height * signedOdd * 0.5f);
	int r = (int)floorf(y / height);
	float up = truncf(y - height * r);
	if (abs((int)(0.5f * side - side * up / height)) >= into) {
		/* in the corner that belongs to the column before */
		c--;
		r += signedOdd;
		if (up < height * 0.5f) r--;
	}
	*column = c, *row = r;
}

- (void)_column:(NSUInteger *)column row:(NSUInteger *)row at:(CGPoint)p
{
	double x = p.x + _anchorPoint.x * _size.x, y = p.y + _anchorPoint.y * _size.y, w = _tileSize.width, h = _tileSize.height;
	int c = 0, r = 0;
	switch (_shape) {
	case SKTileSetTypeIsometric: {
		/* (on a floor seen from above the sides are at right angles; floats, as macOS counts, for points on a border) */
		float k = (float)(w / h), half = (float)w * 0.5f, side = sqrtf(half * half * 2), unit = half / side;
		float right = (float)x, up = (float)y * k - half * _columns;
		x = floorf((right * unit - up * unit) / side), y = floorf((right * unit + up * unit) / side);
		break;
	}
	case SKTileSetTypeHexagonalFlat:
		hexagon((float)x, (float)y, _side, (float)h, &c, &r);
		*column = (NSUInteger)(NSInteger)c, *row = (NSUInteger)(NSInteger)r;
		return;
	case SKTileSetTypeHexagonalPointy:
		hexagon((float)y, (float)x, _side, (float)w, &r, &c);
		*column = (NSUInteger)(NSInteger)c, *row = (NSUInteger)(NSInteger)r;
		return;
	default: x = floor(x / w), y = floor(y / h);
	}
	/* (what is to the left or below counts as the first) */
	*column = x > 0 ? x < 0x1p63 ? (NSUInteger)x : NSUIntegerMax : 0;
	*row = y > 0 ? y < 0x1p63 ? (NSUInteger)y : NSUIntegerMax : 0;
}
- (NSUInteger)tileColumnIndexFromPosition:(CGPoint)p
{
	NSUInteger column, row;
	[self _column:&column row:&row at:p];
	return column;
}
- (NSUInteger)tileRowIndexFromPosition:(CGPoint)p
{
	NSUInteger column, row;
	[self _column:&column row:&row at:p];
	return row;
}

/* --- which tiles there are --- */

- (uint32_t)_tileOf:(SKTileGroup *)g definition:(SKTileDefinition *)d
{
	NSUInteger i = g ? [_tileSet.tileGroups indexOfObjectIdenticalTo:g] : NSNotFound, j = d ? [[_tileSet _definitions] indexOfObjectIdenticalTo:d] : NSNotFound;
	return (uint32_t)(i < NoGroup ? i : NoGroup) << 16 | (uint32_t)(j < NoDefinition ? j : NoDefinition);
}

- (SKTileGroup *)tileGroupAtColumn:(NSUInteger)column row:(NSUInteger)row
{
	if (column >= _columns || row >= _rows) return nil;
	uint32_t i = group(_tiles[row * _columns + column]);
	NSArray *groups = _tileSet.tileGroups;
	return i < groups.count ? groups[i] : nil;
}
- (SKTileDefinition *)tileDefinitionAtColumn:(NSUInteger)column row:(NSUInteger)row
{
	if (column >= _columns || row >= _rows) return nil;
	uint32_t i = definition(_tiles[row * _columns + column]);
	NSArray *definitions = [_tileSet _definitions];
	return i < definitions.count ? definitions[i] : nil;
}

- (void)setTileGroup:(SKTileGroup *)g forColumn:(NSUInteger)column row:(NSUInteger)row
{
	if (column >= _columns || row >= _rows) return;
	_tiles[row * _columns + column] = [self _tileOf:g definition:nil];
	[self _mapFrom:row * _columns + column];
}
- (void)setTileGroup:(SKTileGroup *)g andTileDefinition:(SKTileDefinition *)d forColumn:(NSUInteger)column row:(NSUInteger)row
{
	if (column >= _columns || row >= _rows || [_tileSet _definitions].count == 0) return;
	_tiles[row * _columns + column] = [self _tileOf:g definition:d];
	[self _mapFrom:row * _columns + column];
}
- (void)fillWithTileGroup:(SKTileGroup *)g
{
	uint32_t tile = [self _tileOf:g definition:nil];
	for (NSUInteger i = 0; i < _columns * _rows; i++) {
		_tiles[i] = tile;
		[self _chooseAt:i];
	}
}

- (void)_mapAll
{
	for (NSUInteger i = 0; i < _columns * _rows; i++) [self _mapFrom:i];
}

/* One of some by their weights; if none has any, each is as likely. */
static SKTileDefinition *chosen(NSArray<SKTileDefinition *> *from)
{
	if (from.count < 2) return from.firstObject;
	uint64_t all = 0;
	for (SKTileDefinition *d in from) all += d.placementWeight;
	if (all == 0) return from[arc4random_uniform((uint32_t)from.count)];
	uint64_t at = arc4random_uniform((uint32_t)MIN(all, UINT32_MAX));
	for (SKTileDefinition *d in from) {
		if (at < d.placementWeight) return d;
		at -= d.placementWeight;
	}
	return from.lastObject;
}

/* Without looking at the neighbours: a tile that has only a group gets one of its first rule's. */
- (void)_chooseAt:(NSUInteger)i
{
	NSArray<SKTileGroup *> *groups = _tileSet.tileGroups;
	uint32_t g = group(_tiles[i]);
	if (g >= groups.count || definition(_tiles[i]) < [_tileSet _definitions].count) return;
	if (groups[g].rules.count) _tiles[i] = [self _tileOf:groups[g] definition:chosen(groups[g].rules.firstObject.tileDefinitions)];
}

/*
 * Fits a tile that was changed to its neighbours by its group's rules, then those that this may
 * change, and so on. Beyond the edge a group goes on. If no rule fits the changed tile, its
 * neighbours become its group's; any other that no rule fits becomes the default group's, or empty.
 */
- (void)_mapFrom:(NSUInteger)start
{
	if (!_enableAutomapping) {
		[self _chooseAt:start];
		return;
	}
	NSArray<SKTileGroup *> *groups = _tileSet.tileGroups;
	NSUInteger cells = _columns * _rows, queued = 1, taken = 0, room = 16, most = 64 * cells;
	uint8_t *waits = calloc(cells, 1);
	uint32_t *queue = malloc(room * sizeof(uint32_t)), first = group(_tiles[start]);
	BOOL again = NO; /* the changed one is looked at twice at most */
	if (waits == NULL || queue == NULL) {
		free(waits), free(queue);
		return;
	}
	queue[0] = (uint32_t)start;
	waits[start] = 1;
	BOOL square = _shape != SKTileSetTypeHexagonalFlat && _shape != SKTileSetTypeHexagonalPointy;
	int sides = square ? 8 : 6;
	while (taken < queued && taken < most) {
		NSUInteger at = queue[taken++], around[8];
		waits[at] = 0;
		NSInteger x = (NSInteger)(at % _columns), y = (NSInteger)(at / _columns);
		const Step *steps = square ? squares : _shape == SKTileSetTypeHexagonalFlat ? flat[x & 1] : pointy[y & 1];
		for (int i = 0; i < sides; i++) {
			NSInteger nx = x + steps[i].x, ny = y + steps[i].y;
			around[i] = nx < 0 || ny < 0 || nx >= (NSInteger)_columns || ny >= (NSInteger)_rows ? NSNotFound : (NSUInteger)ny * _columns + (NSUInteger)nx;
		}
		uint32_t tile = _tiles[at], own = group(tile);
		BOOL spreads = at == start; /* an empty one matters to its neighbours only if it was changed */
		if (own != NoGroup && own >= groups.count) {
			_tiles[at] = Nothing;
		} else if (own != NoGroup) {
			SKTileGroup *g = groups[own];
			NSArray<SKTileDefinition *> *fitting;
			BOOL plain = [g _isPlain];
			if (plain) {
				fitting = g.rules.firstObject.tileDefinitions;
			} else {
				NSUInteger mask = 0;
				for (int i = 0; i < sides; i++) {
					NSUInteger n = around[i];
					if (n == NSNotFound) {
						/* the tile at the edge that is nearest to what isn't there */
						NSInteger nx = x + steps[i].x, ny = y + steps[i].y;
						nx = MAX(0, MIN(nx, (NSInteger)_columns - 1)), ny = MAX(0, MIN(ny, (NSInteger)_rows - 1));
						n = (NSUInteger)ny * _columns + (NSUInteger)nx;
					}
					if (group(_tiles[n]) == own) mask |= 1u << i;
				}
				fitting = [g _definitionsBeside:mask type:_shape];
			}
			SKTileDefinition *d = chosen(fitting);
			if (d) {
				spreads = NO;
				BOOL fits = NO;
				for (SKTileDefinition *f in fitting) fits |= [self _tileOf:g definition:f] == tile;
				uint32_t new = [self _tileOf:g definition:d];
				if (!fits && new != tile) _tiles[at] = new, spreads = YES;
			} else if (plain) {
				spreads = NO;
			} else if (at == start && own == first) {
				spreads = NO;
				for (int i = 0; i < sides; i++) {
					NSUInteger n = around[i];
					if (n == NSNotFound) continue;
					_tiles[n] = own << 16 | NoDefinition;
					if (waits[n] || (n == start && again)) continue;
					again |= n == start;
					if (queued == room) {
						uint32_t *more = realloc(queue, (room *= 2) * sizeof(uint32_t));
						if (more == NULL) break;
						queue = more;
					}
					queue[queued++] = (uint32_t)n;
					waits[n] = 1;
				}
			} else {
				_tiles[at] = g == _tileSet.defaultTileGroup ? Nothing : [self _tileOf:_tileSet.defaultTileGroup definition:nil];
				spreads = YES;
			}
		}
		for (int i = 0; i < sides && spreads; i++) {
			NSUInteger n = around[i];
			if (n == NSNotFound || waits[n] || (n == start && again)) continue;
			again |= n == start;
			if (queued == room) {
				uint32_t *more = realloc(queue, (room *= 2) * sizeof(uint32_t));
				if (more == NULL) break;
				queue = more;
			}
			queue[queued++] = (uint32_t)n;
			waits[n] = 1;
		}
	}
	free(waits), free(queue);
}

/* --- drawing --- */

- (void)_update:(double)time speed:(float)speed paused:(BOOL)paused
{
	[super _update:time speed:speed paused:paused];
	if (!isnan(_seen) && !paused && !_paused) _shown += MAX(0, time - _seen);
	_seen = time;
}

- (CGRect)_content { return CGRectStandardize(CGRectMake(-_anchorPoint.x * _size.x, -_anchorPoint.y * _size.y, _size.x, _size.y)); }

/* The lower tiles are over the higher. In a row the first is on top on squares, else the last;
 * the rows of an isometric map are its diagonals here.
 * A definition's size begins at the lower left corner of its tile. */
- (void)_addTo:(SKDrawing *)drawing transform:(CGAffineTransform)t alpha:(float)alpha z:(double)z
{
	NSArray<SKTileDefinition *> *definitions = [_tileSet _definitions];
	NSUInteger n = definitions.count;
	SKRGBA color = SKMixed(_rgba, _colorBlendFactor);
	if (n == 0 || _tiles == NULL || (color.a <= 0 && _blendMode == SKBlendModeAlpha)) return;
	/* each definition once, for a map has many tiles of a few */
	NSMutableArray *textures = [NSMutableArray arrayWithCapacity:n];
	CGAffineTransform *units = malloc(n * sizeof(CGAffineTransform));
	if (units == NULL) return;
	for (NSUInteger i = 0; i < n; i++) {
		SKTileDefinition *d = definitions[i];
		[textures addObject:[d _textureAt:_shown] ?: NSNull.null];
		units[i] = CGAffineTransformConcat([d _unit], CGAffineTransformMakeScale(d.size.width, d.size.height));
	}
	NSInteger columns = (NSInteger)_columns, rows = (NSInteger)_rows, lines = _shape == SKTileSetTypeIsometric ? columns + rows - 1 : rows;
	for (NSInteger j = 0; j < lines * columns; j++) {
		NSInteger x = j % columns, y = rows - 1 - j / columns;
		if (_shape == SKTileSetTypeIsometric) y += x;
		if (_shape == SKTileSetTypeGrid) x = columns - 1 - x;
		if (y < 0 || y >= rows) continue;
		NSUInteger i = (NSUInteger)(y * columns + x);
		uint32_t d = definition(_tiles[i]);
		if (d >= n || textures[d] == NSNull.null || units[d].a * units[d].d == units[d].b * units[d].c) continue;
		CGPoint c = [self centerOfTileAtColumn:(NSUInteger)x row:(NSUInteger)y];
		SKTexture *texture = textures[d];
		SKDrawItem *item = [drawing add:SKDrawQuad z:z];
		CGAffineTransform place = units[d];
		place.tx += c.x - _tileSize.width / 2, place.ty += c.y - _tileSize.height / 2;
		item->transform = CGAffineTransformConcat(place, t);
		item->texture = texture;
		item->part = texture.textureRect;
		item->color = color;
		item->alpha = alpha;
		item->blend = _blendMode;
	}
	free(units);
}
@end
