/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Warps: the grids, what they make of a rect, and the action that goes from one to another. */
#import "SK_Finch.h"

@implementation SKWarpGeometry
+ (BOOL)supportsSecureCoding { return YES; }
- (id)copyWithZone:(NSZone *)zone { return [[self.class allocWithZone:zone] init]; }
- (void)encodeWithCoder:(NSCoder *)c {}
- (instancetype)initWithCoder:(NSCoder *)c { return [super init]; }
@end

@implementation SKWarpGeometryGrid {
	NSInteger _columns, _rows;
	NSData *_from, *_to; /* a point for each corner of the cells, by rows, the lowest first */
}
+ (BOOL)supportsSecureCoding { return YES; }

+ (instancetype)grid { return [[self alloc] init]; }
+ (instancetype)gridWithColumns:(NSInteger)cols rows:(NSInteger)rows { return [[self alloc] initWithColumns:cols rows:rows sourcePositions:NULL destPositions:NULL]; }
+ (instancetype)gridWithColumns:(NSInteger)cols rows:(NSInteger)rows sourcePositions:(const vector_float2 *)from destPositions:(const vector_float2 *)to
{
	return [[self alloc] initWithColumns:cols rows:rows sourcePositions:from destPositions:to];
}

- (instancetype)init { return [self initWithColumns:1 rows:1 sourcePositions:NULL destPositions:NULL]; }

- (instancetype)initWithColumns:(NSInteger)cols rows:(NSInteger)rows sourcePositions:(const vector_float2 *)from destPositions:(const vector_float2 *)to
{
	if (cols < 1 || rows < 1) [NSException raise:NSInvalidArgumentException format:@"SKWarpGeometryGrid: numberOfColumns and numberOfRows must be greater than or equal to 1"];
	if (cols > 1 << 15 || rows > 1 << 15) [NSException raise:NSInvalidArgumentException format:@"SKWarpGeometryGrid: too many columns or rows"];
	if ((self = [super init])) {
		_columns = cols;
		_rows = rows;
		size_t bytes = (size_t)self.vertexCount * sizeof(vector_float2);
		NSMutableData *even = nil;
		if (from == NULL || to == NULL) {
			even = [NSMutableData dataWithLength:bytes];
			vector_float2 *p = even.mutableBytes;
			for (NSInteger y = 0; y <= rows; y++)
				for (NSInteger x = 0; x <= cols; x++) *p++ = (vector_float2){ (float)x / cols, (float)y / rows };
		}
		_from = from ? [NSData dataWithBytes:from length:bytes] : even;
		_to = to ? [NSData dataWithBytes:to length:bytes] : even;
	}
	return self;
}

- (id)copyWithZone:(NSZone *)zone { return [[self.class allocWithZone:zone] initWithColumns:_columns rows:_rows sourcePositions:_from.bytes destPositions:_to.bytes]; }

static NSArray *listed(NSData *points)
{
	NSMutableArray *a = [NSMutableArray array];
	const vector_float2 *p = points.bytes;
	for (size_t i = 0; i < points.length / sizeof *p; i++) [a addObject:@[ @(p[i].x), @(p[i].y) ]];
	return a;
}

static NSData *points(id list, NSUInteger count)
{
	if (![list isKindOfClass:NSArray.class] || [list count] != count) return nil;
	NSMutableData *d = [NSMutableData dataWithLength:count * sizeof(vector_float2)];
	vector_float2 *p = d.mutableBytes;
	for (NSArray *pair in list) {
		if (![pair isKindOfClass:NSArray.class] || pair.count != 2 || ![pair[0] isKindOfClass:NSNumber.class] || ![pair[1] isKindOfClass:NSNumber.class]) return nil;
		*p++ = (vector_float2){ [pair[0] floatValue], [pair[1] floatValue] };
	}
	return d;
}

- (void)encodeWithCoder:(NSCoder *)c
{
	[c encodeInteger:1 forKey:@"_SKWarpGeometryGridVersion"];
	[c encodeInteger:_columns forKey:@"_numberOfColumns"];
	[c encodeInteger:_rows forKey:@"_numberOfRows"];
	[c encodeObject:listed(_from) forKey:@"_sourcePositions"];
	[c encodeObject:listed(_to) forKey:@"_destPositions"];
}

- (instancetype)initWithCoder:(NSCoder *)c
{
	if ((self = [super init])) {
		_columns = [c decodeIntegerForKey:@"_numberOfColumns"];
		_rows = [c decodeIntegerForKey:@"_numberOfRows"];
		if (_columns < 1 || _rows < 1 || _columns > 1 << 15 || _rows > 1 << 15) return nil;
		NSSet *kinds = [NSSet setWithObjects:NSArray.class, NSNumber.class, nil];
		_from = points([c decodeObjectOfClasses:kinds forKey:@"_sourcePositions"], (NSUInteger)self.vertexCount);
		_to = points([c decodeObjectOfClasses:kinds forKey:@"_destPositions"], (NSUInteger)self.vertexCount);
		if (_from == nil || _to == nil) return nil;
	}
	return self;
}

- (NSInteger)numberOfColumns { return _columns; }
- (NSInteger)numberOfRows { return _rows; }
- (NSInteger)vertexCount { return (_columns + 1) * (_rows + 1); }

- (vector_float2)_point:(NSInteger)index of:(NSData *)points
{
	if (index < 0 || index >= self.vertexCount) [NSException raise:NSInvalidArgumentException format:@"SKWarpGeometryGrid: index must be in the range [0, vertexCount - 1]"];
	return ((const vector_float2 *)points.bytes)[index];
}
- (vector_float2)sourcePositionAtIndex:(NSInteger)index { return [self _point:index of:_from]; }
- (vector_float2)destPositionAtIndex:(NSInteger)index { return [self _point:index of:_to]; }

- (instancetype)gridByReplacingSourcePositions:(const vector_float2 *)from { return [[self.class alloc] initWithColumns:_columns rows:_rows sourcePositions:from destPositions:_to.bytes]; }
- (instancetype)gridByReplacingDestPositions:(const vector_float2 *)to { return [[self.class alloc] initWithColumns:_columns rows:_rows sourcePositions:_from.bytes destPositions:to]; }

- (CGRect)_bounds
{
	const vector_float2 *p = _to.bytes;
	vector_float2 low = p[0], high = p[0];
	for (NSInteger i = 1; i < self.vertexCount; i++) low = simd_min(low, p[i]), high = simd_max(high, p[i]);
	return CGRectMake(low.x, low.y, high.x - low.x, high.y - low.y);
}

static vector_float2 inside(const vector_float2 corner[4], float x, float y)
{
	return simd_mix(simd_mix(corner[0], corner[1], (vector_float2)x), simd_mix(corner[2], corner[3], (vector_float2)x), (vector_float2)y);
}

/* Each cell in 2^levels parts each way, evenly between its corners, and each part in two triangles
 * along the line from its lower left to its upper right corner. */
- (NSData *)_meshWithLevels:(NSInteger)levels
{
	/* (past this many, parts are smaller than pixels) */
	int parts = 1 << (levels < 0 || levels > 6 ? 6 : levels);
	while (parts > 1 && (double)_columns * _rows * parts * parts > 1 << 18) parts /= 2;
	NSMutableData *mesh = [NSMutableData dataWithLength:(size_t)_columns * _rows * parts * parts * 6 * sizeof(SKMeshPoint)];
	SKMeshPoint *out = mesh.mutableBytes;
	const vector_float2 *from = _from.bytes, *to = _to.bytes;
	static const int order[6][2] = { { 0, 0 }, { 1, 0 }, { 1, 1 }, { 0, 0 }, { 1, 1 }, { 0, 1 } };
	for (NSInteger r = 0; r < _rows; r++)
		for (NSInteger c = 0; c < _columns; c++) {
			NSInteger i = r * (_columns + 1) + c, j = i + _columns + 1;
			const vector_float2 a[4] = { from[i], from[i + 1], from[j], from[j + 1] }, b[4] = { to[i], to[i + 1], to[j], to[j + 1] };
			for (int y = 0; y < parts; y++)
				for (int x = 0; x < parts; x++)
					for (int k = 0; k < 6; k++, out++) {
						float u = (float)(x + order[k][0]) / parts, v = (float)(y + order[k][1]) / parts;
						out->from = inside(a, u, v);
						out->to = inside(b, u, v);
					}
		}
	return mesh;
}

- (SKWarpGeometryGrid *)_to:(SKWarpGeometryGrid *)other at:(float)t
{
	NSInteger count = self.vertexCount;
	NSMutableData *from = [NSMutableData dataWithData:_from], *to = [NSMutableData dataWithData:_to];
	vector_float2 *a = from.mutableBytes, *b = to.mutableBytes;
	const vector_float2 *c = other->_from.bytes, *d = other->_to.bytes;
	for (NSInteger i = 0; i < count; i++) a[i] = simd_mix(a[i], c[i], (vector_float2)t), b[i] = simd_mix(b[i], d[i], (vector_float2)t);
	return [[SKWarpGeometryGrid alloc] initWithColumns:_columns rows:_rows sourcePositions:a destPositions:b];
}

- (BOOL)_fits:(SKWarpGeometryGrid *)other { return other && other->_columns == _columns && other->_rows == _rows; }
@end

/* --- the action --- */

@interface SKAnimateWarp : SKAction { @public NSArray<SKWarpGeometryGrid *> *_grids; NSArray<NSNumber *> *_times; BOOL _restore; SKWarpGeometry *_old; } @end

@implementation SKAnimateWarp
- (id)copyWithZone:(NSZone *)z
{
	SKAnimateWarp *a = [super copyWithZone:z];
	a->_grids = _grids, a->_times = _times, a->_restore = _restore;
	return a;
}

- (void)encodeWithCoder:(NSCoder *)c
{
	[super encodeWithCoder:c];
	[c encodeObject:_grids forKey:@"_grids"];
	[c encodeObject:_times forKey:@"_times"];
	[c encodeBool:_restore forKey:@"_restore"];
}

- (instancetype)initWithCoder:(NSCoder *)c
{
	if ((self = [super initWithCoder:c])) {
		_grids = [c decodeObjectOfClasses:[NSSet setWithObjects:NSArray.class, SKWarpGeometryGrid.class, nil] forKey:@"_grids"];
		_times = [c decodeObjectOfClasses:[NSSet setWithObjects:NSArray.class, NSNumber.class, nil] forKey:@"_times"];
		_restore = [c decodeBoolForKey:@"_restore"];
		if (![_grids isKindOfClass:NSArray.class] || ![_times isKindOfClass:NSArray.class] || _grids.count != _times.count) return nil;
	}
	return self;
}

/* (as it is, on macOS too) */
- (SKAction *)reversedAction { return [self copy]; }

- (void)_begin:(SKNode *)n
{
	if ([n conformsToProtocol:@protocol(SKWarpable)]) _old = ((SKNode<SKWarpable> *)n).warpGeometry;
}

/* From the node's own grid, if it has one of the same kind; if not, the first is there at once. */
- (void)_apply:(float)t node:(SKNode *)node
{
	if (![node conformsToProtocol:@protocol(SKWarpable)] || _grids.count == 0) return;
	SKNode<SKWarpable> *n = (SKNode<SKWarpable> *)node;
	if (t >= 1) {
		n.warpGeometry = _restore ? _old : _grids.lastObject;
		return;
	}
	double now = t * _duration, since = 0;
	SKWarpGeometryGrid *last = [_old isKindOfClass:SKWarpGeometryGrid.class] ? (SKWarpGeometryGrid *)_old : nil;
	for (NSUInteger i = 0; i < _grids.count; i++) {
		double end = _times[i].doubleValue;
		if (now < end || i == _grids.count - 1) {
			float part = end > since ? MIN(1, (now - since) / (end - since)) : 1;
			n.warpGeometry = [_grids[i] _fits:last] ? [last _to:_grids[i] at:part] : _grids[i];
			return;
		}
		since = end;
		last = _grids[i];
	}
}
@end

@implementation SKAction (SKWarpable)
+ (SKAction *)animateWithWarps:(NSArray<SKWarpGeometry *> *)warps times:(NSArray<NSNumber *> *)times restore:(BOOL)restore
{
	if (warps.count == 0 || warps.count != times.count) [NSException raise:NSInvalidArgumentException format:@"SKAction: 'warps' and 'times' arrays must have non-zero and equal counts"];
	for (SKWarpGeometryGrid *w in warps)
		if (![w isKindOfClass:SKWarpGeometryGrid.class] || ![w _fits:(SKWarpGeometryGrid *)warps[0]]) [NSException raise:NSInvalidArgumentException format:@"SKAction: 'warps' must all have the same number of rows and columns"];
	SKAnimateWarp *a = [[SKAnimateWarp alloc] init];
	a->_grids = (NSArray<SKWarpGeometryGrid *> *)[warps copy];
	a->_times = [times copy];
	a->_restore = restore;
	a->_duration = times.lastObject.doubleValue;
	return a;
}

+ (SKAction *)animateWithWarps:(NSArray<SKWarpGeometry *> *)warps times:(NSArray<NSNumber *> *)times { return [self animateWithWarps:warps times:times restore:NO]; }
+ (SKAction *)warpTo:(SKWarpGeometry *)warp duration:(NSTimeInterval)duration { return warp ? [self animateWithWarps:@[ warp ] times:@[ @(duration) ]] : nil; }
@end
