/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * SceneKit: the shapes that are made from a few numbers. The vertices come in macOS's order, since apps
 * index into them and map textures by them.
 */
#import "SCN_Finch.h"

/* A mesh this large is a mistake or an attack; counts are held to it. */
static int Count(NSInteger n) { return (int)MIN(MAX(n, 0), 4096); }

#define NUMBER(name, setter) \
    - (CGFloat)name { return _##name; } \
    - (void)setter:(CGFloat)value { _##name = value; [self _finchReshape]; }
#define COUNT(name, setter) \
    - (NSInteger)name { return _##name; } \
    - (void)setter:(NSInteger)value { _##name = value; [self _finchReshape]; }

/*
 * The triangles between a column of vertices and the next one, `step` further on. At a point (a pole, a cone's
 * tip) the quads are single triangles.
 */
static void Strip(FSCNMesh *m, uint32_t a, int rows, uint32_t step, BOOL pointBelow, BOOL pointAbove)
{
    for (int j = 0; j < rows - 1; j++, a++) {
        BOOL below = pointBelow && j == 0, above = pointAbove && j == rows - 2 && !below;
        if (!above) [m triangle:a :a + step + 1 :a + 1];
        if (!below) [m triangle:a :a + step :a + step + 1];
    }
}

/* Rows of vertices, one after the other. */
static void Rows(FSCNMesh *m, uint32_t base, int columns, int rows)
{
    for (int j = 0; j < rows - 1; j++)
        for (int i = 0; i < columns - 1; i++) {
            uint32_t a = base + (uint32_t)(j * columns + i), b = a + (uint32_t)columns;
            [m triangle:a :a + 1 :b + 1];
            [m triangle:a :b + 1 :b];
        }
}

/* Round the y axis from -z by -x. */
static simd_float3 Round(int i, int count)
{
    double t = 2 * M_PI * i / count;
    return simd_make_float3((float)-sin(t), 0, (float)-cos(t));
}

/* A flat ring or disc at y, facing up or down: its rim and its inner rim (or the middle) by turns. */
static void Cap(FSCNMesh *m, int count, float outer, float inner, float y, BOOL up)
{
    uint32_t first = (uint32_t)(m->vertices.length / sizeof(FSCNVertex));
    for (int i = 0; i <= count; i++) {
        simd_float3 d = Round(i, count), n = { 0, up ? 1 : -1, 0 };
        float u = -d.z / 2, v = -d.x / 2, k = outer != 0 ? inner / outer : 0;
        if (!up) d.x = -d.x;
        d.y = 0;
        [m add:d * outer + simd_make_float3(0, y, 0) normal:n u:0.5f + u v:0.5f + v];
        [m add:d * inner + simd_make_float3(0, y, 0) normal:n u:0.5f + u * k v:0.5f + v * k];
    }
    for (int i = 0; i < count; i++) {
        uint32_t a = first + (uint32_t)i * 2;
        if (inner > 0) Strip(m, a, 2, 2, NO, NO);
        else [m triangle:a :a + 2 :a + 3];
    }
    [m endElement];
}

/* The side of a cylinder or a cone. */
static void Side(FSCNMesh *m, int count, int rows, float bottom, float top, float height)
{
    uint32_t first = (uint32_t)(m->vertices.length / sizeof(FSCNVertex));
    for (int i = 0; i <= count; i++) {
        simd_float3 d = Round(i, count);
        for (int j = 0; j <= rows; j++) {
            float t = rows ? (float)j / rows : 0;
            [m add:d * (bottom + (top - bottom) * t) + simd_make_float3(0, height * (t - 0.5f), 0) normal:d u:(float)i / count v:1 - t];
        }
    }
    for (int i = 0; i < count; i++) Strip(m, first + (uint32_t)(i * (rows + 1)), rows + 1, (uint32_t)rows + 1, bottom == 0, top == 0);
    [m endElement];
}

#pragma mark - Plane

@implementation SCNPlane { CGFloat _width, _height, _cornerRadius; NSInteger _widthSegmentCount, _heightSegmentCount, _cornerSegmentCount; }
+ (instancetype)planeWithWidth:(CGFloat)width height:(CGFloat)height
{
    SCNPlane *p = [self new];
    p.width = width;
    p.height = height;
    return p;
}
- (instancetype)init
{
    if ((self = [super init])) {
        _width = _height = 1;
        _widthSegmentCount = _heightSegmentCount = 1;
        _cornerSegmentCount = 10;
    }
    return self;
}
NUMBER(width, setWidth)
NUMBER(height, setHeight)
NUMBER(cornerRadius, setCornerRadius)
COUNT(widthSegmentCount, setWidthSegmentCount)
COUNT(heightSegmentCount, setHeightSegmentCount)
COUNT(cornerSegmentCount, setCornerSegmentCount)
+ (NSString *)_finchPrefix { return @""; }
+ (NSArray *)_finchNumbers { return @[ @"width", @"height", @"cornerRadius" ]; }
+ (NSArray *)_finchCounts { return @[ @"widthSegmentCount", @"heightSegmentCount", @"cornerSegmentCount" ]; }
- (BOOL)_finchLow:(simd_float3 *)low high:(simd_float3 *)high radius:(float *)radius
{
    *high = simd_make_float3((float)_width / 2, (float)_height / 2, 0);
    *low = -*high;
    *radius = simd_length(*high);
    return YES;
}
- (FSCNMesh *)_finchMesh
{
    FSCNMesh *m = [FSCNMesh new];
    m->plainIndices = YES;
    int columns = Count(_widthSegmentCount), rows = Count(_heightSegmentCount), corner = MAX(Count(_cornerSegmentCount), 1);
    float w = (float)_width, h = (float)_height, r = (float)fmax(0, fmin(_cornerRadius, fmin(_width, _height) / 2)), x = w / 2 - r, y = h / 2 - r;
    simd_float3 n = { 0, 0, 1 };
    void (^add)(float, float) = ^(float px, float py) { [m add:simd_make_float3(px, py, 0) normal:n u:w != 0 ? px / w + 0.5f : 0 v:h != 0 ? 0.5f - py / h : 0]; };
    if (!columns || !rows) return m;
    for (int j = 0; j <= rows; j++)
        for (int i = 0; i <= columns; i++) add(-x + 2 * x * i / columns, -y + 2 * y * j / rows);
    Rows(m, 0, columns + 1, rows + 1);
    if (r > 0) {
        /* round the outside, from the bottom left; the first point comes last */
        uint32_t base = (uint32_t)((columns + 1) * (rows + 1)), around = (uint32_t)(4 * corner + 2 * columns + 2 * rows), at = 0;
        float cx[4] = { -x, x, x, -x }, cy[4] = { -y, -y, y, y };
        NSMutableArray<NSValue *> *points = [NSMutableArray new];
        for (int side = 0; side < 4; side++) {
            int along = side % 2 ? rows : columns, next = (side + 1) % 4;
            for (int i = 0; i <= corner; i++) {
                double t = M_PI + M_PI_2 * (side + (double)i / corner);
                [points addObject:[NSValue valueWithPoint:NSMakePoint(cx[side] + r * cos(t), cy[side] + r * sin(t))]];
            }
            simd_float2 out = { r * (side == 1 ? 1 : side == 3 ? -1 : 0), r * (side == 0 ? -1 : side == 2 ? 1 : 0) };
            for (int i = 1; i < along; i++) {
                float t = (float)i / along;
                [points addObject:[NSValue valueWithPoint:NSMakePoint(cx[side] + (cx[next] - cx[side]) * t + out.x, cy[side] + (cy[next] - cy[side]) * t + out.y)]];
            }
        }
        for (uint32_t i = 1; i <= around; i++) {
            NSPoint p = points[i % around].pointValue;
            add((float)p.x, (float)p.y);
        }
#define AROUND(i) (base + ((i) + around - 1) % around)
        for (int side = 0; side < 4; side++) {
            int along = side % 2 ? rows : columns, wide = columns + 1;
            int inner[4] = { 0, columns, rows * wide + columns, rows * wide }, step[4] = { 1, wide, -1, -wide };
            uint32_t in = (uint32_t)inner[side];
            for (int i = 0; i < corner; i++, at++) [m triangle:in :AROUND(at) :AROUND(at + 1)];
            for (int i = 0; i < along; i++, at++) {
                uint32_t next = (uint32_t)((int)in + step[side]);
                [m triangle:in :AROUND(at) :AROUND(at + 1)];
                [m triangle:AROUND(at + 1) :next :in];
                in = next;
            }
        }
#undef AROUND
    }
    [m endElement];
    return m;
}
@end

#pragma mark - Box

@implementation SCNBox { CGFloat _width, _height, _length, _chamferRadius; NSInteger _widthSegmentCount, _heightSegmentCount, _lengthSegmentCount, _chamferSegmentCount; }
+ (instancetype)boxWithWidth:(CGFloat)width height:(CGFloat)height length:(CGFloat)length chamferRadius:(CGFloat)chamfer
{
    SCNBox *b = [self new];
    b.width = width;
    b.height = height;
    b.length = length;
    b.chamferRadius = chamfer;
    return b;
}
- (instancetype)init
{
    if ((self = [super init])) {
        _width = _height = _length = 1;
        _widthSegmentCount = _heightSegmentCount = _lengthSegmentCount = 1;
        _chamferSegmentCount = 10;
    }
    return self;
}
NUMBER(width, setWidth)
NUMBER(height, setHeight)
NUMBER(length, setLength)
NUMBER(chamferRadius, setChamferRadius)
COUNT(widthSegmentCount, setWidthSegmentCount)
COUNT(heightSegmentCount, setHeightSegmentCount)
COUNT(lengthSegmentCount, setLengthSegmentCount)
COUNT(chamferSegmentCount, setChamferSegmentCount)
+ (NSString *)_finchPrefix { return @"box"; }
+ (NSArray *)_finchNumbers { return @[ @"width", @"height", @"length", @"chamferRadius" ]; }
+ (NSArray *)_finchCounts { return @[ @"widthSegmentCount", @"heightSegmentCount", @"lengthSegmentCount", @"chamferSegmentCount" ]; }
- (BOOL)_finchLow:(simd_float3 *)low high:(simd_float3 *)high radius:(float *)radius
{
    *high = simd_make_float3((float)_width, (float)_height, (float)_length) / 2;
    *low = -*high;
    *radius = simd_length(*high);
    return YES;
}

/* A place along one of a face's sides: where the flat part has it, how far round the edge (-1...1), and the texture's place. */
typedef struct { float at, round, texture; } Along;

/* The flat part's places, then those of the rounded edges at either end. */
static NSUInteger Places(Along *to, NSUInteger blocks[3], float half, float chamfer, int segments, int edge)
{
    NSUInteger n = 0;
    float flat = half - chamfer, part = half != 0 ? chamfer / (2 * half) : 0;
    for (int i = 0; i <= segments; i++) {
        float t = (float)i / segments;
        to[n++] = (Along){ -flat + 2 * flat * t, 0, part + (1 - 2 * part) * t };
    }
    blocks[0] = n;
    blocks[1] = blocks[2] = 0;
    if (!edge) return n;
    for (int i = 0; i <= edge; i++) to[n++] = (Along){ -flat, (float)i / edge - 1, part * i / edge };
    for (int i = 0; i <= edge; i++) to[n++] = (Along){ flat, (float)i / edge, 1 - part * (edge - i) / edge };
    blocks[1] = blocks[2] = (NSUInteger)edge + 1;
    return n;
}

- (FSCNMesh *)_finchMesh
{
    FSCNMesh *m = [FSCNMesh new];
    m->plainIndices = YES;
    int segments[3] = { Count(_widthSegmentCount), Count(_heightSegmentCount), Count(_lengthSegmentCount) };
    if (!segments[0] || !segments[1] || !segments[2]) return m;
    simd_float3 half = simd_make_float3((float)_width, (float)_height, (float)_length) / 2;
    float chamfer = fmaxf(0, fminf((float)_chamferRadius, simd_reduce_min(half)));
    /* each face has half of each edge */
    int edge = chamfer > 0 ? MAX(Count(_chamferSegmentCount) / 2, 1) : 0;
    /* across, up and out of the front, right, back, left, top and bottom faces */
    static const struct { int across, up, out; float acrossSign, upSign, outSign; } faces[6] = {
        { 0, 1, 2, 1, 1, 1 }, { 2, 1, 0, -1, 1, 1 }, { 0, 1, 2, -1, 1, -1 }, { 2, 1, 0, 1, 1, -1 }, { 0, 2, 1, 1, -1, 1 }, { 0, 2, 1, 1, 1, -1 },
    };
    uint32_t first = 0;
    for (int f = 0; f < 6; f++) {
        int across = faces[f].across, up = faces[f].up, out = faces[f].out;
        simd_float3 a = { 0, 0, 0 }, b = a, n = a;
        a[across] = faces[f].acrossSign;
        b[up] = faces[f].upSign;
        n[out] = faces[f].outSign;
        NSMutableData *columnData = [NSMutableData dataWithLength:sizeof(Along) * (NSUInteger)(segments[across] + 2 * edge + 3)];
        NSMutableData *rowData = [NSMutableData dataWithLength:sizeof(Along) * (NSUInteger)(segments[up] + 2 * edge + 3)];
        Along *columns = columnData.mutableBytes, *rows = rowData.mutableBytes;
        NSUInteger columnBlocks[3], rowBlocks[3];
        NSUInteger columnCount = Places(columns, columnBlocks, half[across], chamfer, segments[across], edge);
        NSUInteger rowCount = Places(rows, rowBlocks, half[up], chamfer, segments[up], edge);
        for (NSUInteger i = 0; i < columnCount; i++)
            for (NSUInteger j = 0; j < rowCount; j++) {
                Along c = columns[i], r = rows[j];
                /* between the face's direction, the two edges' and the corner's */
                float s = fabsf(c.round), t = fabsf(r.round);
                simd_float3 toC = n + a * copysignf(1, c.round), toR = n + b * copysignf(1, r.round);
                simd_float3 corner = simd_normalize(toC + b * copysignf(1, r.round));
                /* an edge goes round by the angle; a corner blends its four directions */
                simd_float3 normal = s == 0 || t == 0
                    ? n * cosf((s + t) * (float)M_PI_4) + (s > 0 ? a * copysignf(1, c.round) : b * copysignf(1, r.round)) * sinf((s + t) * (float)M_PI_4)
                    : simd_normalize((1 - s) * (1 - t) * n + s * (1 - t) * simd_normalize(toC) + (1 - s) * t * simd_normalize(toR) + s * t * corner);
                [m add:a * c.at + b * r.at + n * (half[out] - chamfer) + normal * chamfer normal:normal u:c.texture v:1 - r.texture];
            }
        uint32_t column = first;
        for (int block = 0; block < 3; block++) {
            for (NSUInteger i = 0; i + 1 < columnBlocks[block]; i++, column += (uint32_t)rowCount) {
                uint32_t row = column;
                for (int k = 0; k < 3; k++) {
                    Strip(m, row, (int)rowBlocks[k], (uint32_t)rowCount, NO, NO);
                    row += (uint32_t)rowBlocks[k];
                }
            }
            if (columnBlocks[block]) column += (uint32_t)rowCount;
        }
        first += (uint32_t)(columnCount * rowCount);
    }
    [m endElement];
    return m;
}
@end

#pragma mark - Pyramid

@implementation SCNPyramid { CGFloat _width, _height, _length; NSInteger _widthSegmentCount, _heightSegmentCount, _lengthSegmentCount; }
+ (instancetype)pyramidWithWidth:(CGFloat)width height:(CGFloat)height length:(CGFloat)length
{
    SCNPyramid *p = [self new];
    p.width = width;
    p.height = height;
    p.length = length;
    return p;
}
- (instancetype)init
{
    if ((self = [super init])) {
        _width = _height = _length = 1;
        _widthSegmentCount = _heightSegmentCount = _lengthSegmentCount = 1;
    }
    return self;
}
NUMBER(width, setWidth)
NUMBER(height, setHeight)
NUMBER(length, setLength)
COUNT(widthSegmentCount, setWidthSegmentCount)
COUNT(heightSegmentCount, setHeightSegmentCount)
COUNT(lengthSegmentCount, setLengthSegmentCount)
+ (NSString *)_finchPrefix { return @"pyramid"; }
+ (NSArray *)_finchNumbers { return @[ @"width", @"height", @"length" ]; }
+ (NSArray *)_finchCounts { return @[ @"widthSegmentCount", @"heightSegmentCount", @"lengthSegmentCount" ]; }
- (BOOL)_finchLow:(simd_float3 *)low high:(simd_float3 *)high radius:(float *)radius
{
    float x = (float)_width / 2, h = (float)_height, z = (float)_length / 2;
    *low = simd_make_float3(-x, 0, -z);
    *high = simd_make_float3(x, h, z);
    *radius = simd_length(simd_make_float3(x, h / 2, z));
    return YES;
}
- (FSCNMesh *)_finchMesh
{
    FSCNMesh *m = [FSCNMesh new];
    int across = Count(_widthSegmentCount), up = Count(_heightSegmentCount), along = Count(_lengthSegmentCount);
    if (!across || !up || !along) return m;
    float x = (float)_width / 2, h = (float)_height, z = (float)_length / 2;
    simd_float3 top = { 0, h, 0 };
    simd_float3 corners[5] = { { -x, 0, z }, { x, 0, z }, { x, 0, -z }, { -x, 0, -z }, { -x, 0, z } };
    simd_float3 normals[4] = { { 0, z, h }, { h, x, 0 }, { 0, z, -h }, { -h, x, 0 } };
    uint32_t first = 0;
    for (int side = 0; side < 4; side++) {
        int count = side % 2 ? along : across;
        for (int i = 0; i <= count; i++)
            for (int j = 0; j <= up; j++) {
                float s = (float)i / count, t = (float)j / up;
                [m add:simd_mix(simd_mix(corners[side], corners[side + 1], s), top, t) normal:simd_normalize(normals[side]) u:s v:1 - t];
            }
        for (int i = 0; i < count; i++, first += (uint32_t)up + 1) Strip(m, first, up + 1, (uint32_t)up + 1, NO, YES);
        first += (uint32_t)up + 1;
        [m endElement];
    }
    for (int j = 0; j <= along; j++)
        for (int i = 0; i <= across; i++) {
            float s = (float)i / across, t = (float)j / along;
            [m add:simd_make_float3(x * (2 * s - 1), 0, z * (2 * t - 1)) normal:simd_make_float3(0, -1, 0) u:s v:1 - t];
        }
    Rows(m, first, across + 1, along + 1);
    [m endElement];
    return m;
}
@end

#pragma mark - Sphere

@implementation SCNSphere { CGFloat _radius; NSInteger _segmentCount; BOOL _geodesic; }
+ (instancetype)sphereWithRadius:(CGFloat)radius
{
    SCNSphere *s = [self new];
    s.radius = radius;
    return s;
}
- (instancetype)init
{
    if ((self = [super init])) {
        _radius = 0.5;
        _segmentCount = 24;
    }
    return self;
}
NUMBER(radius, setRadius)
COUNT(segmentCount, setSegmentCount)
- (BOOL)isGeodesic { return _geodesic; }
- (void)setGeodesic:(BOOL)geodesic { _geodesic = geodesic; [self _finchReshape]; }
+ (NSString *)_finchPrefix { return @"sphere"; }
+ (NSArray *)_finchNumbers { return @[ @"radius" ]; }
+ (NSArray *)_finchCounts { return @[ @"segmentCount", @"geodesic" ]; }
- (BOOL)_finchLow:(simd_float3 *)low high:(simd_float3 *)high radius:(float *)radius
{
    *radius = (float)_radius;
    *high = simd_make_float3(*radius, *radius, *radius);
    *low = -*high;
    return YES;
}

/* The texture's place on a sphere seen from the front. */
static simd_float2 SpherePlace(simd_float3 n)
{
    return simd_make_float2(0.5f + asinf(simd_clamp(n.x, -1.0f, 1.0f)) / (float)M_PI, 0.5f - asinf(simd_clamp(n.y, -1.0f, 1.0f)) / (float)M_PI);
}

/* An icosahedron whose triangles are cut in four, again and again. */
- (FSCNMesh *)_finchGeodesic
{
    FSCNMesh *m = [FSCNMesh new];
    int levels = 0;
    for (NSInteger edge = 1; levels < 7 && _segmentCount > 5 + edge; edge *= 3) levels++;
    m->plainIndices = levels == 0;
    NSMutableData *points = [NSMutableData new], *corners = [NSMutableData new];
    float y = 1 / sqrtf(5), r = 2 * y;
    float places[21][2];
    void (^add)(simd_float3) = ^(simd_float3 p) { [points appendBytes:&p length:sizeof p]; };
    for (int i = 0; i < 5; i++) { add(simd_make_float3(0, -1, 0)); places[i][0] = i / 5.0f; places[i][1] = 1; }
    for (int i = 0; i < 6; i++) {
        double t = 2 * M_PI * i / 5;
        add(simd_make_float3(r * (float)sin(t), -y, r * (float)cos(t)));
        places[5 + i][0] = i / 5.0f;
        places[5 + i][1] = 2 / 3.0f;
    }
    for (int i = 0; i < 5; i++) {
        double t = 2 * M_PI * (i + 0.5) / 5;
        add(simd_make_float3(r * (float)sin(t), y, r * (float)cos(t)));
        places[11 + i][0] = (i + 0.5f) / 5;
        places[11 + i][1] = 1 / 3.0f;
    }
    for (int i = 0; i < 5; i++) { add(simd_make_float3(0, 1, 0)); places[16 + i][0] = i / 5.0f; places[16 + i][1] = 0; }
    static const uint32_t start[60] = {
        0, 6, 5, 1, 7, 6, 2, 8, 7, 3, 9, 8, 4, 10, 9, 5, 6, 11, 11, 6, 12, 6, 7, 12, 12, 7, 13, 13, 7, 8,
        13, 8, 14, 8, 9, 14, 14, 9, 15, 9, 10, 15, 15, 5, 11, 15, 11, 16, 11, 12, 17, 12, 13, 18, 13, 14, 19, 14, 15, 20,
    };
    [corners appendBytes:start length:sizeof start];
    for (int level = 0; level < levels; level++) {
        /* new points in the middle of the edges, numbered by the edges' ends */
        NSUInteger count = corners.length / 4;
        const uint32_t *from = corners.bytes;
        NSMutableData *edgeData = [NSMutableData dataWithLength:count * 8];
        uint64_t *edges = edgeData.mutableBytes;
        for (NSUInteger i = 0; i < count; i++) {
            uint32_t a = from[i], b = from[i % 3 == 2 ? i - 2 : i + 1];
            edges[i] = (uint64_t)MIN(a, b) << 32 | MAX(a, b);
        }
        qsort_b(edges, count, 8, ^int(const void *a, const void *b) {
            uint64_t p = *(const uint64_t *)a, q = *(const uint64_t *)b;
            return p < q ? -1 : p > q;
        });
        NSUInteger unique = 0;
        for (NSUInteger i = 0; i < count; i++) if (!i || edges[i] != edges[i - 1]) edges[unique++] = edges[i];
        uint32_t base = (uint32_t)(points.length / sizeof(simd_float3));
        for (NSUInteger i = 0; i < unique; i++) {
            const simd_float3 *p = points.bytes;
            add(simd_normalize(p[edges[i] >> 32] + p[(uint32_t)edges[i]]));
        }
        uint32_t (^middle)(uint32_t, uint32_t) = ^(uint32_t a, uint32_t b) {
            uint64_t edge = (uint64_t)MIN(a, b) << 32 | MAX(a, b);
            NSUInteger low = 0, high = unique;
            while (low < high) {
                NSUInteger half = (low + high) / 2;
                if (((const uint64_t *)edgeData.bytes)[half] < edge) low = half + 1;
                else high = half;
            }
            return base + (uint32_t)low;
        };
        /* the first corner's triangle stays in its place, the other three go to the end */
        NSMutableData *next = [NSMutableData new], *rest = [NSMutableData new];
        for (NSUInteger i = 0; i < count; i += 3) {
            uint32_t a = from[i], b = from[i + 1], c = from[i + 2], ab = middle(a, b), bc = middle(b, c), ca = middle(c, a);
            [next appendBytes:(uint32_t[]){ a, ab, ca } length:12];
            [rest appendBytes:(uint32_t[]){ ca, bc, c, ca, ab, bc, ab, b, bc } length:36];
        }
        [next appendData:rest];
        corners = next;
    }
    const simd_float3 *p = points.bytes;
    NSUInteger count = points.length / sizeof(simd_float3);
    NSMutableData *second = levels ? nil : [NSMutableData new];
    for (NSUInteger i = 0; i < count; i++) {
        simd_float2 place = SpherePlace(p[i]);
        [second appendBytes:&place length:sizeof place];
        if (!levels) place = simd_make_float2(places[i][0], places[i][1]);
        [m add:p[i] * (float)_radius normal:p[i] u:place.x v:place.y];
    }
    m->secondUV = second;
    m->indices = corners;
    [m endElement];
    return m;
}
- (FSCNMesh *)_finchMesh
{
    if (_geodesic) return [self _finchGeodesic];
    FSCNMesh *m = [FSCNMesh new];
    int count = Count(_segmentCount);
    for (int i = 0; count && i <= count; i++) {
        simd_float3 d = Round(i, count);
        for (int j = 0; j <= count; j++) {
            double t = M_PI * j / count;
            simd_float3 n = d * (float)sin(t);
            n.y = (float)-cos(t);
            [m add:n * (float)_radius normal:n u:(float)i / count v:1 - (float)j / count];
        }
    }
    for (int i = 0; i < count; i++) Strip(m, (uint32_t)(i * (count + 1)), count + 1, (uint32_t)count + 1, YES, YES);
    [m endElement];
    return m;
}
@end

#pragma mark - Cylinder, cone, tube

@implementation SCNCylinder { CGFloat _radius, _height; NSInteger _radialSegmentCount, _heightSegmentCount; }
+ (instancetype)cylinderWithRadius:(CGFloat)radius height:(CGFloat)height
{
    SCNCylinder *c = [self new];
    c.radius = radius;
    c.height = height;
    return c;
}
- (instancetype)init
{
    if ((self = [super init])) {
        _radius = 0.5;
        _height = 1;
        _radialSegmentCount = 48;
        _heightSegmentCount = 1;
    }
    return self;
}
NUMBER(radius, setRadius)
NUMBER(height, setHeight)
COUNT(radialSegmentCount, setRadialSegmentCount)
COUNT(heightSegmentCount, setHeightSegmentCount)
+ (NSString *)_finchPrefix { return @"cylinder"; }
+ (NSArray *)_finchNumbers { return @[ @"radius", @"height" ]; }
+ (NSArray *)_finchCounts { return @[ @"radialSegmentCount", @"heightSegmentCount" ]; }
static void RoundBounds(CGFloat r, CGFloat h, simd_float3 *low, simd_float3 *high, float *radius)
{
    *high = simd_make_float3((float)r, (float)h / 2, (float)r);
    *low = -*high;
    *radius = hypotf((float)r, (float)h / 2);
}
- (BOOL)_finchLow:(simd_float3 *)low high:(simd_float3 *)high radius:(float *)radius { RoundBounds(_radius, _height, low, high, radius); return YES; }
- (FSCNMesh *)_finchMesh
{
    FSCNMesh *m = [FSCNMesh new];
    int count = Count(_radialSegmentCount);
    if (!count) return m;
    float r = (float)_radius, h = (float)_height;
    Side(m, count, Count(_heightSegmentCount), r, r, h);
    Cap(m, count, r, 0, h / 2, YES);
    Cap(m, count, r, 0, -h / 2, NO);
    return m;
}
@end

@implementation SCNCone { CGFloat _topRadius, _bottomRadius, _height; NSInteger _radialSegmentCount, _heightSegmentCount; }
+ (instancetype)coneWithTopRadius:(CGFloat)top bottomRadius:(CGFloat)bottom height:(CGFloat)height
{
    SCNCone *c = [self new];
    c.topRadius = top;
    c.bottomRadius = bottom;
    c.height = height;
    return c;
}
- (instancetype)init
{
    if ((self = [super init])) {
        _bottomRadius = 0.5;
        _height = 1;
        _radialSegmentCount = 48;
        _heightSegmentCount = 1;
    }
    return self;
}
NUMBER(topRadius, setTopRadius)
NUMBER(bottomRadius, setBottomRadius)
NUMBER(height, setHeight)
COUNT(radialSegmentCount, setRadialSegmentCount)
COUNT(heightSegmentCount, setHeightSegmentCount)
+ (NSString *)_finchPrefix { return @"cone"; }
+ (NSArray *)_finchNumbers { return @[ @"topRadius", @"bottomRadius", @"height" ]; }
+ (NSArray *)_finchCounts { return @[ @"radialSegmentCount", @"heightSegmentCount" ]; }
- (BOOL)_finchLow:(simd_float3 *)low high:(simd_float3 *)high radius:(float *)radius
{
    RoundBounds(fmax(_topRadius, _bottomRadius), _height, low, high, radius);
    return YES;
}
- (FSCNMesh *)_finchMesh
{
    FSCNMesh *m = [FSCNMesh new];
    int count = Count(_radialSegmentCount);
    if (!count) return m;
    float top = (float)_topRadius, bottom = (float)_bottomRadius, h = (float)_height;
    Side(m, count, Count(_heightSegmentCount), bottom, top, h);
    if (top > 0) Cap(m, count, top, 0, h / 2, YES);
    if (bottom > 0) Cap(m, count, bottom, 0, -h / 2, NO);
    return m;
}
@end

@implementation SCNTube { CGFloat _innerRadius, _outerRadius, _height; NSInteger _radialSegmentCount, _heightSegmentCount; }
+ (instancetype)tubeWithInnerRadius:(CGFloat)inner outerRadius:(CGFloat)outer height:(CGFloat)height
{
    SCNTube *t = [self new];
    t.innerRadius = inner;
    t.outerRadius = outer;
    t.height = height;
    return t;
}
- (instancetype)init
{
    if ((self = [super init])) {
        _innerRadius = 0.25;
        _outerRadius = 0.5;
        _height = 1;
        _radialSegmentCount = 48;
        _heightSegmentCount = 1;
    }
    return self;
}
NUMBER(innerRadius, setInnerRadius)
NUMBER(outerRadius, setOuterRadius)
NUMBER(height, setHeight)
COUNT(radialSegmentCount, setRadialSegmentCount)
COUNT(heightSegmentCount, setHeightSegmentCount)
+ (NSString *)_finchPrefix { return @"tube"; }
+ (NSArray *)_finchNumbers { return @[ @"innerRadius", @"outerRadius", @"height" ]; }
+ (NSArray *)_finchCounts { return @[ @"radialSegmentCount", @"heightSegmentCount" ]; }
- (BOOL)_finchLow:(simd_float3 *)low high:(simd_float3 *)high radius:(float *)radius { RoundBounds(_outerRadius, _height, low, high, radius); return YES; }
- (FSCNMesh *)_finchMesh
{
    FSCNMesh *m = [FSCNMesh new];
    int count = Count(_radialSegmentCount), rows = Count(_heightSegmentCount);
    float inner = (float)_innerRadius, outer = (float)_outerRadius, h = (float)_height;
    if (!count || !(inner < outer)) return m;
    Side(m, count, rows, outer, outer, h);
    /* the inside, from the top down */
    uint32_t first = (uint32_t)((count + 1) * (rows + 1));
    for (int i = 0; i <= count; i++) {
        simd_float3 d = Round(i, count);
        for (int j = 0; j <= rows; j++) {
            float t = rows ? (float)j / rows : 0;
            [m add:d * inner + simd_make_float3(0, h * (0.5f - t), 0) normal:-d u:1 - (float)i / count v:t];
        }
    }
    for (int i = 0; i < count; i++) Strip(m, first + (uint32_t)(i * (rows + 1)), rows + 1, (uint32_t)rows + 1, NO, NO);
    [m endElement];
    Cap(m, count, outer, inner, h / 2, YES);
    Cap(m, count, outer, inner, -h / 2, NO);
    return m;
}
@end

#pragma mark - Capsule, torus

@implementation SCNCapsule { CGFloat _capRadius, _height; NSInteger _radialSegmentCount, _heightSegmentCount, _capSegmentCount; }
+ (instancetype)capsuleWithCapRadius:(CGFloat)radius height:(CGFloat)height
{
    SCNCapsule *c = [self new];
    c.capRadius = radius;
    c.height = height;
    return c;
}
- (instancetype)init
{
    if ((self = [super init])) {
        _capRadius = 0.5;
        _height = 2;
        _radialSegmentCount = 48;
        _heightSegmentCount = 1;
        _capSegmentCount = 24;
    }
    return self;
}
NUMBER(capRadius, setCapRadius)
NUMBER(height, setHeight)
COUNT(radialSegmentCount, setRadialSegmentCount)
COUNT(heightSegmentCount, setHeightSegmentCount)
COUNT(capSegmentCount, setCapSegmentCount)
+ (NSString *)_finchPrefix { return @"capsule"; }
+ (NSArray *)_finchNumbers { return @[ @"capRadius", @"height" ]; }
+ (NSArray *)_finchCounts { return @[ @"radialSegmentCount", @"heightSegmentCount", @"capSegmentCount" ]; }
- (BOOL)_finchLow:(simd_float3 *)low high:(simd_float3 *)high radius:(float *)radius
{
    RoundBounds(_capRadius, _height, low, high, radius);
    *radius = (float)_height / 2;
    return YES;
}
- (FSCNMesh *)_finchMesh
{
    FSCNMesh *m = [FSCNMesh new];
    int count = Count(_radialSegmentCount), rows = Count(_heightSegmentCount), cap = Count(_capSegmentCount);
    if (!count || !rows || !cap) return m;
    float h = (float)_height, r = fminf((float)_capRadius, h / 2), straight = h / 2 - r, part = h != 0 ? r / h : 0;
    for (int i = 0; i <= count; i++) {
        simd_float3 d = Round(i, count), up = { 0, 1, 0 };
        float u = (float)i / count;
        for (int j = 0; j <= cap; j++) {
            double t = M_PI_2 * j / cap;
            simd_float3 n = d * (float)sin(t) - up * (float)cos(t);
            [m add:n * r - up * straight normal:n u:u v:1 - part * j / cap];
        }
        for (int j = 0; j <= rows; j++) {
            float t = (float)j / rows;
            [m add:d * r + up * straight * (2 * t - 1) normal:d u:u v:1 - part - (1 - 2 * part) * t];
        }
        for (int j = 0; j <= cap; j++) {
            double t = M_PI_2 * j / cap;
            simd_float3 n = d * (float)cos(t) + up * (float)sin(t);
            [m add:n * r + up * straight normal:n u:u v:part * (cap - j) / cap];
        }
    }
    uint32_t step = (uint32_t)(2 * (cap + 1) + rows + 1);
    for (int i = 0; i < count; i++) {
        uint32_t a = (uint32_t)i * step;
        Strip(m, a, cap + 1, step, YES, NO);
        Strip(m, a + (uint32_t)cap + 1, rows + 1, step, NO, NO);
        Strip(m, a + (uint32_t)(cap + rows) + 2, cap + 1, step, NO, YES);
    }
    [m endElement];
    return m;
}
@end

@implementation SCNTorus { CGFloat _ringRadius, _pipeRadius; NSInteger _ringSegmentCount, _pipeSegmentCount; }
+ (instancetype)torusWithRingRadius:(CGFloat)ring pipeRadius:(CGFloat)pipe
{
    SCNTorus *t = [self new];
    t.ringRadius = ring;
    t.pipeRadius = pipe;
    return t;
}
- (instancetype)init
{
    if ((self = [super init])) {
        _ringRadius = 0.5;
        _pipeRadius = 0.25;
        _ringSegmentCount = 48;
        _pipeSegmentCount = 24;
    }
    return self;
}
NUMBER(ringRadius, setRingRadius)
NUMBER(pipeRadius, setPipeRadius)
COUNT(ringSegmentCount, setRingSegmentCount)
COUNT(pipeSegmentCount, setPipeSegmentCount)
+ (NSString *)_finchPrefix { return @"torus"; }
+ (NSArray *)_finchNumbers { return @[ @"ringRadius", @"pipeRadius" ]; }
+ (NSArray *)_finchCounts { return @[ @"ringSegmentCount", @"pipeSegmentCount" ]; }
- (BOOL)_finchLow:(simd_float3 *)low high:(simd_float3 *)high radius:(float *)radius
{
    *radius = (float)(_ringRadius + _pipeRadius);
    *high = simd_make_float3(*radius, (float)_pipeRadius, *radius);
    *low = -*high;
    return YES;
}
- (FSCNMesh *)_finchMesh
{
    FSCNMesh *m = [FSCNMesh new];
    int ring = Count(_ringSegmentCount), pipe = Count(_pipeSegmentCount);
    if (!ring || !pipe) return m;
    for (int i = 0; i <= ring; i++) {
        simd_float3 d = Round(i, ring);
        for (int j = 0; j <= pipe; j++) {
            /* from the inside of the ring down and round */
            double t = 2 * M_PI * j / pipe;
            simd_float3 n = d * (float)-cos(t);
            n.y = (float)-sin(t);
            [m add:d * (float)_ringRadius + n * (float)_pipeRadius normal:n u:(float)i / ring v:1 - (float)j / pipe];
        }
    }
    for (int i = 0; i < ring; i++) Strip(m, (uint32_t)(i * (pipe + 1)), pipe + 1, (uint32_t)pipe + 1, NO, NO);
    [m endElement];
    return m;
}
@end

#pragma mark - Floor

@implementation SCNFloor {
    CGFloat _width, _length, _reflectivity, _reflectionFalloffStart, _reflectionFalloffEnd, _reflectionResolutionScaleFactor;
    NSUInteger _reflectionCategoryBitMask;
}
+ (instancetype)floor { return [self new]; }
- (instancetype)init
{
    if ((self = [super init])) {
        _reflectivity = 0.25;
        _reflectionResolutionScaleFactor = 1;
        _reflectionCategoryBitMask = NSUIntegerMax;
    }
    return self;
}
NUMBER(width, setWidth)
NUMBER(length, setLength)
NUMBER(reflectivity, setReflectivity)
NUMBER(reflectionFalloffStart, setReflectionFalloffStart)
NUMBER(reflectionFalloffEnd, setReflectionFalloffEnd)
NUMBER(reflectionResolutionScaleFactor, setReflectionResolutionScaleFactor)
- (NSUInteger)reflectionCategoryBitMask { return _reflectionCategoryBitMask; }
- (void)setReflectionCategoryBitMask:(NSUInteger)mask { _reflectionCategoryBitMask = mask; }
+ (NSString *)_finchPrefix { return @""; }
+ (NSArray *)_finchNumbers { return @[ @"width", @"length", @"reflectivity", @"reflectionFalloffStart", @"reflectionFalloffEnd" ]; }
+ (NSArray *)_finchCounts { return @[ @"reflectionCategoryBitMask" ]; }
- (instancetype)_finchCopyShape:(SCNGeometry *)to
{
    ((SCNFloor *)to).reflectionResolutionScaleFactor = _reflectionResolutionScaleFactor;
    return [super _finchCopyShape:to];
}
- (NSString *)description
{
    return [NSString stringWithFormat:self.name ? @"<%@: %p '%@'>" : @"<%@: %p>", self.class, self, self.name];
}
/* Without a width or a length it goes on for ever. */
- (BOOL)_finchLow:(simd_float3 *)low high:(simd_float3 *)high radius:(float *)radius
{
    float x = _width > 0 ? (float)_width : 1e9f, z = _length > 0 ? (float)_length : 1e9f;
    *low = simd_make_float3(-x, 0, -z);
    *high = simd_make_float3(x, 1e-5f, z);
    *radius = simd_length(simd_make_float2(x, z));
    return YES;
}
/* Ten squares by ten over what is seen of it, which the renderer lays on the ground. */
- (FSCNMesh *)_finchMesh
{
    FSCNMesh *m = [FSCNMesh new];
    m->plainIndices = YES;
    for (int j = 0; j <= 10; j++)
        for (int i = 0; i <= 10; i++)
            [m add:simd_make_float3(i / 5.0f - 1, 1 - j / 5.0f, 0) normal:simd_make_float3(0, 0, 1) u:i / 10.0f v:1 - j / 10.0f];
    Rows(m, 0, 11, 11);
    [m endElement];
    return m;
}
@end
