/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * SceneKit: paths and text given a depth. A path is flattened, its outlines are sorted into outsides and
 * holes, the faces are cut into triangles by clipping ears, and the sides follow the outlines, round the
 * edge if the shape has a chamfer.
 */
#import "SCN_Finch.h"
#import <CoreText/CoreText.h>

typedef struct {
    simd_double2 at;
    simd_double2 in, out;       /* the outward normals of what ends and what begins here */
    simd_double2 inset;         /* where the point goes for each unit of the chamfer */
    double limit;               /* and how far, before an edge next to it has no length */
} Spot;

/* One closed outline. The outside of it is on the right hand. */
@interface FSCNOutline : NSObject {
@public
    NSMutableData *points;      /* Spot */
    int depth;                  /* how many outlines are round it */
    NSInteger parent;
}
@end
@implementation FSCNOutline
- (instancetype)init
{
    if ((self = [super init])) {
        points = [NSMutableData new];
        parent = -1;
    }
    return self;
}
@end
static Spot *Spots(FSCNOutline *o) { return o->points.mutableBytes; }
static NSInteger SpotCount(FSCNOutline *o) { return (NSInteger)(o->points.length / sizeof(Spot)); }

static double Cross(simd_double2 a, simd_double2 b) { return a.x * b.y - a.y * b.x; }
static simd_double2 Right(simd_double2 d) { double l = simd_length(d); return l > 0 ? simd_make_double2(d.y, -d.x) / l : simd_make_double2(0, 0); }
static double Area(FSCNOutline *o)
{
    const Spot *p = Spots(o);
    double area = 0;
    for (NSInteger i = 0, n = SpotCount(o); i < n; i++) area += Cross(p[i].at, p[(i + 1) % n].at) / 2;
    return area;
}

#pragma mark - Flattening

/* A curve in halves until its middle is as near as the flatness asks. */
static int Steps(const simd_double2 c[4], double flatness)
{
    double bend = 0.75 * fmax(simd_length(c[0] - 2 * c[1] + c[2]), simd_length(c[1] - 2 * c[2] + c[3]));
    int steps = 1;
    for (; bend > fmax(flatness, 1e-6) && steps < 1024; bend /= 4) steps *= 2;
    return steps;
}
/* Points of an outline that are nearer than this are one, whatever the size of the shape. */
#define NEAR 0.01
static void AddSpot(NSMutableData *points, simd_double2 at, simd_double2 in, simd_double2 out)
{
    Spot p = { .at = at, .in = in, .out = out, .limit = INFINITY };
    [points appendBytes:&p length:sizeof p];
}
/* macOS counts the steps of a curve with one control point by a rule of its own. */
static int QuadSteps(simd_double2 a, simd_double2 m, simd_double2 b, double flatness)
{
    double bend = simd_length(a - 2 * m + b) / 1.5396;
    int steps = 1;
    for (; bend > fmax(flatness, 1e-6) && steps < 1024; bend /= 4 * M_SQRT2) steps *= 2;
    return steps;
}
static void AddCurve(NSMutableData *points, const simd_double2 c[4], int steps)
{
    for (int i = 0; i <= steps; i++) {
        double t = (double)i / steps, s = 1 - t;
        simd_double2 at = s * s * s * c[0] + 3 * s * s * t * c[1] + 3 * s * t * t * c[2] + t * t * t * c[3];
        simd_double2 d = s * s * (c[1] - c[0]) + 2 * s * t * (c[2] - c[1]) + t * t * (c[3] - c[2]);
        if (simd_length_squared(d) < 1e-20) d = i < steps ? c[2] - c[0] : c[3] - c[1];
        AddSpot(points, at, Right(d), Right(d));
    }
}
static simd_double2 Pair(CGPoint p) { return simd_make_double2(p.x, p.y); }

/* The outlines of a path. The points of an outline carry the normals of its pieces; where two pieces meet there are two points. */
static NSArray<FSCNOutline *> *Flatten(CGPathRef path, double flatness)
{
    NSMutableArray<FSCNOutline *> *outlines = [NSMutableArray new];
    if (!path) return outlines;
    __block FSCNOutline *current = nil;
    __block simd_double2 start = { 0, 0 }, last = { 0, 0 };
    void (^line)(simd_double2) = ^(simd_double2 to) {
        if (simd_distance_squared(to, last) > 1e-20) {
            simd_double2 n = Right(to - last);
            AddSpot(current->points, last, n, n);
            AddSpot(current->points, to, n, n);
        }
        last = to;
    };
    void (^close)(void) = ^{
        if (current) line(start);
        if (current && SpotCount(current)) [outlines addObject:current];
        current = nil;
    };
    CGPathApplyWithBlock(path, ^(const CGPathElement *e) {
        if (e->type == kCGPathElementMoveToPoint) {
            close();
            start = last = Pair(e->points[0]);
            return;
        }
        if (!current) { current = [FSCNOutline new]; start = last; }
        if (e->type == kCGPathElementAddLineToPoint) line(Pair(e->points[0]));
        else if (e->type == kCGPathElementAddQuadCurveToPoint) {
            simd_double2 m = Pair(e->points[0]), to = Pair(e->points[1]), c[4] = { last, last + (m - last) * 2 / 3, to + (m - to) * 2 / 3, to };
            AddCurve(current->points, c, QuadSteps(last, m, to, flatness));
            last = to;
        } else if (e->type == kCGPathElementAddCurveToPoint) {
            simd_double2 c[4] = { last, Pair(e->points[0]), Pair(e->points[1]), Pair(e->points[2]) };
            AddCurve(current->points, c, Steps(c, flatness));
            last = c[3];
        } else if (e->type == kCGPathElementCloseSubpath) {
            close();
            last = start;
        }
    });
    close();
    /* where pieces meet, one point with both normals */
    for (FSCNOutline *o in outlines) {
        const Spot *from = Spots(o);
        NSMutableData *joined = [NSMutableData new];
        for (NSInteger i = 0, n = SpotCount(o); i < n; i++) {
            Spot *previous = joined.length ? (Spot *)((char *)joined.mutableBytes + joined.length) - 1 : NULL;
            if (previous && simd_distance(previous->at, from[i].at) < NEAR) previous->out = from[i].out;
            else [joined appendBytes:&from[i] length:sizeof(Spot)];
        }
        Spot *p = joined.mutableBytes, *end = p + joined.length / sizeof(Spot) - 1;
        if (end > p && simd_distance(p->at, end->at) < NEAR) {
            p->in = end->in;
            joined.length -= sizeof(Spot);
        }
        o->points = joined;
    }
    return outlines;
}

#pragma mark - Outsides and holes

/* Whether an outline crosses itself; it has no inside then. */
static BOOL Crosses(FSCNOutline *o)
{
    const Spot *p = Spots(o);
    NSInteger n = SpotCount(o);
    if (n < 4) return NO;
    /* the edges from left to right, so that only those that overlap are compared */
    NSMutableData *data = [NSMutableData dataWithLength:(NSUInteger)n * sizeof(NSInteger)];
    NSInteger *order = data.mutableBytes;
    for (NSInteger i = 0; i < n; i++) order[i] = i;
#define LEFT(i) fmin(p[i].at.x, p[((i) + 1) % n].at.x)
#define RIGHT(i) fmax(p[i].at.x, p[((i) + 1) % n].at.x)
    qsort_b(order, (size_t)n, sizeof *order, ^int(const void *a, const void *b) {
        double x = LEFT(*(const NSInteger *)a), y = LEFT(*(const NSInteger *)b);
        return x < y ? -1 : x > y;
    });
    for (NSInteger i = 0; i < n; i++) {
        simd_double2 a = p[order[i]].at, b = p[(order[i] + 1) % n].at;
        for (NSInteger j = i + 1; j < n && LEFT(order[j]) < RIGHT(order[i]); j++) {
            simd_double2 c = p[order[j]].at, d = p[(order[j] + 1) % n].at;
            if (Cross(b - a, c - a) * Cross(b - a, d - a) < 0 && Cross(d - c, a - c) * Cross(d - c, b - c) < 0) return YES;
        }
    }
#undef LEFT
#undef RIGHT
    return NO;
}
static BOOL Inside(FSCNOutline *o, simd_double2 at)
{
    const Spot *p = Spots(o);
    BOOL inside = NO;
    for (NSInteger i = 0, n = SpotCount(o), j = n - 1; i < n; j = i++) {
        simd_double2 a = p[i].at, b = p[j].at;
        if ((a.y > at.y) != (b.y > at.y) && at.x < (b.x - a.x) * (at.y - a.y) / (b.y - a.y) + a.x) inside = !inside;
    }
    return inside;
}
static void Reverse(FSCNOutline *o)
{
    NSMutableData *data = [NSMutableData dataWithLength:o->points.length];
    const Spot *from = Spots(o);
    Spot *to = data.mutableBytes;
    for (NSInteger i = 0, n = SpotCount(o); i < n; i++) {
        to[i] = from[n - 1 - i];
        to[i].in = -from[n - 1 - i].out;
        to[i].out = -from[n - 1 - i].in;
    }
    o->points = data;
}

/* The outlines that can be used, turned so that the filled part is on the left, with the way the chamfer moves them. */
static NSArray<FSCNOutline *> *Sort(NSArray<FSCNOutline *> *all)
{
    NSMutableArray<FSCNOutline *> *outlines = [NSMutableArray new];
    for (FSCNOutline *o in all) if (SpotCount(o) > 1 && !Crosses(o)) [outlines addObject:o];
    NSUInteger count = outlines.count;
    for (NSUInteger i = 0; i < count; i++) {
        FSCNOutline *o = outlines[i];
        simd_double2 at = Spots(o)[0].at;
        double nearest = INFINITY;
        for (NSUInteger j = 0; j < count; j++) {
            if (j == i || SpotCount(outlines[j]) < 3 || !Inside(outlines[j], at)) continue;
            /* inside of it only if all of it is: outlines that overlap are two shapes */
            BOOL all = YES;
            for (NSInteger k = 0; all && k < SpotCount(o); k++) all = Inside(outlines[j], Spots(o)[k].at);
            if (!all) continue;
            o->depth++;
            double area = fabs(Area(outlines[j]));
            if (area < nearest) { nearest = area; o->parent = (NSInteger)j; }
        }
    }
    for (FSCNOutline *o in outlines) {
        if ((Area(o) < 0) != (o->depth % 2 == 1)) Reverse(o);
        Spot *p = Spots(o);
        NSInteger n = SpotCount(o);
        for (NSInteger i = 0; i < n; i++) {
            simd_double2 a = Right(p[i].at - p[(i + n - 1) % n].at), b = Right(p[(i + 1) % n].at - p[i].at);
            double both = 1 + simd_dot(a, b);
            p[i].inset = both > 1e-6 ? -(a + b) / both : simd_make_double2(0, 0);
        }
        for (NSInteger i = 0; i < n; i++) {
            Spot *q = &p[(i + 1) % n];
            simd_double2 edge = q->at - p[i].at;
            double length = simd_length(edge), shrinks = -simd_dot(q->inset - p[i].inset, edge / length);
            if (shrinks <= 0) continue;
            p[i].limit = fmin(p[i].limit, length / shrinks);
            q->limit = fmin(q->limit, length / shrinks);
        }
    }
    return outlines;
}

#pragma mark - Triangles

/* A ring of corners, which holes are cut into. */
typedef struct { simd_double2 at; uint32_t index; } Corner;

/* Whether p is inside of a triangle: 1 if it is, 0 if it's on its edge, -1 if it's outside. */
static int InTriangle(simd_double2 p, simd_double2 a, simd_double2 b, simd_double2 c)
{
    double least = fmin(Cross(b - a, p - a), fmin(Cross(c - b, p - b), Cross(a - c, p - c)));
    return least > 0 ? 1 : least < 0 ? -1 : 0;
}

/* Whether the line to p leaves corner i on the filled side. Several corners may be at one place. */
static BOOL Faces(const Corner *r, NSInteger n, NSInteger i, simd_double2 p)
{
    simd_double2 d = p - r[i].at, after = r[(i + 1) % n].at - r[i].at, before = r[(i + n - 1) % n].at - r[i].at;
    if (Cross(after, before) > 0) return Cross(after, d) > 0 && Cross(d, before) > 0;
    return !(Cross(before, d) >= 0 && Cross(d, after) >= 0);
}

/* Whether an outline is in the way between two places. */
static BOOL Blocks(NSData *outline, simd_double2 p, simd_double2 q)
{
    const Corner *r = outline.bytes;
    NSInteger n = (NSInteger)(outline.length / sizeof(Corner));
    simd_double2 low = simd_min(p, q), high = simd_max(p, q);
    for (NSInteger i = 0; i < n; i++) {
        simd_double2 a = r[i].at, b = r[(i + 1) % n].at;
        if (fmax(a.x, b.x) < low.x || fmin(a.x, b.x) > high.x || fmax(a.y, b.y) < low.y || fmin(a.y, b.y) > high.y) continue;
        double onA = Cross(q - p, a - p), onB = Cross(q - p, b - p);
        if (onA == 0 && !simd_equal(a, p) && !simd_equal(a, q) && simd_dot(a - p, a - q) < 0) return YES;
        if (onA * onB < 0 && Cross(b - a, p - a) * Cross(b - a, q - a) < 0) return YES;
    }
    return NO;
}

/* Joins a hole to the ring by the shortest way between two of their corners that see each other. */
static void CutIn(NSMutableData *ring, NSArray<NSData *> *holes, NSUInteger which)
{
    NSData *hole = holes[which];
    const Corner *h = hole.bytes, *r = ring.bytes;
    NSInteger n = (NSInteger)(ring.length / sizeof(Corner)), m = (NSInteger)(hole.length / sizeof(Corner)), right = 0;
    for (NSInteger i = 1; i < m; i++) if (h[i].at.x > h[right].at.x) right = i;
    NSMutableData *orderData = [NSMutableData dataWithLength:(NSUInteger)n * sizeof(NSInteger)];
    NSInteger *order = orderData.mutableBytes;
    for (NSInteger i = 0; i < n; i++) order[i] = i;
    for (NSInteger turn = 0; turn < m; turn++) {
        NSInteger start = (right + turn) % m;
        simd_double2 from = h[start].at;
        qsort_b(order, (size_t)n, sizeof *order, ^int(const void *a, const void *b) {
            double x = simd_distance_squared(r[*(const NSInteger *)a].at, from), y = simd_distance_squared(r[*(const NSInteger *)b].at, from);
            return x < y ? -1 : x > y;
        });
        for (NSInteger k = 0; k < n; k++) {
            NSInteger i = order[k];
            simd_double2 to = r[i].at;
            if (simd_equal(from, to) || !Faces(r, n, i, from) || !Faces(h, m, start, to) || Blocks(ring, from, to)) continue;
            BOOL blocked = NO;
            for (NSUInteger other = which; !blocked && other < holes.count; other++) blocked = Blocks(holes[other], from, to);
            if (blocked) continue;
            NSMutableData *joined = [NSMutableData new];
            [joined appendBytes:r length:(NSUInteger)(i + 1) * sizeof *r];
            for (NSInteger j = 0; j <= m; j++) [joined appendBytes:&h[(start + j) % m] length:sizeof *h];
            [joined appendBytes:r + i length:(NSUInteger)(n - i) * sizeof *r];
            [ring setData:joined];
            return;
        }
    }
}

static void Clip(NSData *data, void (^triangle)(uint32_t, uint32_t, uint32_t))
{
    const Corner *r = data.bytes;
    NSInteger n = (NSInteger)(data.length / sizeof(Corner)), left = n;
    if (n < 3) return;
    NSMutableData *links = [NSMutableData dataWithLength:(NSUInteger)n * 2 * sizeof(NSInteger)];
    NSInteger *next = links.mutableBytes, *back = next + n;
    for (NSInteger i = 0; i < n; i++) { next[i] = (i + 1) % n; back[i] = (i + n - 1) % n; }
    /*
     * First the ears that nothing touches; when there are none, those with something on their edge, then
     * corners that are no corners, and at last anything, so that it ends whatever the outline is.
     */
    NSInteger at = 0, tried = 0;
    int allowed = 0;
    while (left > 3) {
        NSInteger a = back[at], c = next[at];
        double turn = Cross(r[at].at - r[a].at, r[c].at - r[at].at);
        BOOL ear = turn > 0 || (allowed == 2 && turn == 0) || allowed == 3;
        for (NSInteger i = next[c]; ear && allowed < 2 && i != a; i = next[i]) {
            simd_double2 p = r[i].at;
            if (simd_equal(p, r[a].at) || simd_equal(p, r[at].at) || simd_equal(p, r[c].at)) continue;
            if (InTriangle(p, r[a].at, r[at].at, r[c].at) >= (allowed ? 1 : 0)) ear = NO;
        }
        if (ear && allowed == 2 && turn > 0) ear = NO;
        if (ear) {
            triangle(r[a].index, r[at].index, r[c].index);
            next[a] = c;
            back[c] = a;
            left--;
            tried = allowed = 0;
            at = next[c];
        } else {
            at = c;
            if (++tried > left) {
                tried = 0;
                allowed++;
            }
        }
    }
    triangle(r[back[at]].index, r[at].index, r[next[at]].index);
}

#pragma mark - The solid

/* A shape's texture lies on the side of its box that each vertex faces. */
static simd_float2 BoxPlace(simd_float3 at, simd_float3 n, simd_float3 low, simd_float3 size)
{
    simd_float3 p = (at - low) / simd_select(size, simd_make_float3(1, 1, 1), size == 0), a = simd_abs(n);
    if (a.z >= a.x - 1e-6f && a.z >= a.y - 1e-6f) return simd_make_float2(n.z >= 0 ? p.x : 1 - p.x, 1 - p.y);
    if (a.x >= a.y) return simd_make_float2(n.x > 0 ? p.z : 1 - p.z, 1 - p.y);
    return simd_make_float2(n.y > 0 ? p.x : 1 - p.x, p.z);
}

typedef struct { double offset, z; simd_double2 in, out; } Ring;      /* the normals: out of the outline, and towards the front */

/* The chamfer from the side to the face. A profile's x is the way to the face and its y what is left of the side. */
static NSData *Rings(CGPathRef profile, double flatness)
{
    NSMutableData *points = [NSMutableData new], *rings = [NSMutableData new];
    if (profile) {
        FSCNOutline *open = nil;
        /* the first outline, without the line that closes it */
        CGMutablePathRef first = CGPathCreateMutable();
        __block int moves = 0;
        CGPathApplyWithBlock(profile, ^(const CGPathElement *e) {
            const CGPoint *p = e->points;
            if (e->type == kCGPathElementMoveToPoint && moves++ == 0) CGPathMoveToPoint(first, NULL, p[0].x, p[0].y);
            if (moves != 1) return;
            if (e->type == kCGPathElementAddLineToPoint) CGPathAddLineToPoint(first, NULL, p[0].x, p[0].y);
            if (e->type == kCGPathElementAddCurveToPoint) CGPathAddCurveToPoint(first, NULL, p[0].x, p[0].y, p[1].x, p[1].y, p[2].x, p[2].y);
            if (e->type == kCGPathElementAddQuadCurveToPoint) CGPathAddQuadCurveToPoint(first, NULL, p[0].x, p[0].y, p[1].x, p[1].y);
        });
        if (!CGPathIsEmpty(first)) {
            CGPoint end = CGPathGetCurrentPoint(first);
            open = Flatten(first, flatness / 10).firstObject;
            CGPathRelease(first);
            NSInteger n = open ? SpotCount(open) : 0, last = n - 1;
            while (last > 0 && simd_distance(Spots(open)[last].at, Pair(end)) > 1e-9) last--;
            for (NSInteger i = 0; last > 0 && i <= last; i++) {
                Spot p = Spots(open)[i];
                if (i == 0) p.in = p.out;
                if (i == last) p.out = p.in;
                [points appendBytes:&p length:sizeof p];
            }
        } else CGPathRelease(first);
    }
    if (!points.length) {
        const double k = 0.5522847498;
        const simd_double2 round[4] = { { 0, 1 }, { k, 1 }, { 1, k }, { 1, 0 } };
        AddCurve(points, round, Steps(round, flatness / 10));
    }
    const Spot *p = points.bytes;
    for (NSUInteger i = 0; i < points.length / sizeof *p; i++) {
        /* the profile goes right and down: what is outside of it is on its left */
        Ring r = { 1 - p[i].at.y, p[i].at.x, { -p[i].in.y, -p[i].in.x }, { -p[i].out.y, -p[i].out.x } };
        [rings appendBytes:&r length:sizeof r];
    }
    return rings;
}

/* Each of the parts is a glyph, or all of a path. */
static FSCNMesh *Extrude(NSArray<NSArray<FSCNOutline *> *> *parts, double depth, double chamfer, SCNChamferMode mode, CGPathRef profile, double flatness)
{
    FSCNMesh *m = [FSCNMesh new];
    m->separate = YES;
    simd_double2 low = { INFINITY, INFINITY }, high = -low;
    for (NSArray<FSCNOutline *> *part in parts)
        for (FSCNOutline *o in part)
            for (NSInteger i = 0; i < SpotCount(o); i++) {
                low = simd_min(low, Spots(o)[i].at);
                high = simd_max(high, Spots(o)[i].at);
            }
    if (depth < 0) depth = 0;
    double half = depth / 2, r = fmax(0, fmin(chamfer, fmin(half, simd_reduce_min(high - low) / 2))), front = mode == SCNChamferModeBack ? 0 : r, back = mode == SCNChamferModeFront ? 0 : r;
    simd_float3 boxLow = simd_make_float3((float)low.x, (float)low.y, (float)-half), size = simd_make_float3((float)(high.x - low.x), (float)(high.y - low.y), (float)depth);
    uint32_t (^add)(simd_double2, double, simd_double3) = ^uint32_t(simd_double2 at, double z, simd_double3 n) {
        simd_float3 p = simd_make_float3((float)at.x, (float)at.y, (float)z), normal = simd_float(n);
        simd_float2 uv = BoxPlace(p, normal, boxLow, size);
        return [m add:p normal:normal u:uv.x v:uv.y];
    };
    for (int side = 0; side < (depth > 0 ? 2 : 1); side++) {
        double inset = side ? back : front, z = side ? -half : half;
        for (NSArray<FSCNOutline *> *part in parts)
            [part enumerateObjectsUsingBlock:^(FSCNOutline *o, NSUInteger place, BOOL *stop) {
                if (o->depth % 2 || SpotCount(o) < 3) return;
                NSData *(^corners)(FSCNOutline *) = ^(FSCNOutline *of) {
                    NSMutableData *ring = [NSMutableData new];
                    for (NSInteger i = 0; i < SpotCount(of); i++) {
                        Spot p = Spots(of)[i];
                        Corner c = { .at = p.at + p.inset * fmin(inset, p.limit) };
                        c.index = add(c.at, z, simd_make_double3(0, 0, side ? -1 : 1));
                        [ring appendBytes:&c length:sizeof c];
                    }
                    return ring;
                };
                NSMutableData *ring = [corners(o) mutableCopy];
                NSMutableArray<NSData *> *holes = [NSMutableArray new];
                for (FSCNOutline *hole in part) if (hole->depth % 2 && hole->parent == (NSInteger)place && SpotCount(hole) > 2) [holes addObject:corners(hole)];
                for (NSUInteger i = 0; i < holes.count; i++) CutIn(ring, holes, i);
                Clip(ring, ^(uint32_t a, uint32_t b, uint32_t c) {
                    if (side) [m triangle:c :b :a];
                    else [m triangle:a :b :c];
                });
            }];
        [m endElement];
    }
    if (depth <= 0) return m;

    /* a band between two outlines of the same points; `out` and `up` are the normals' parts at either end */
    void (^band)(BOOL, double, double, simd_double2, double, double, simd_double2) = ^(BOOL behind, double insetA, double zA, simd_double2 nA, double insetB, double zB, simd_double2 nB) {
        for (NSArray<FSCNOutline *> *part in parts)
            for (FSCNOutline *o in part) {
                const Spot *p = Spots(o);
                NSInteger n = SpotCount(o);
                for (NSInteger i = 0; i < n; i++) {
                    Spot a = p[i], b = p[(i + 1) % n];
                    uint32_t v[4];
                    for (int k = 0; k < 4; k++) {
                        Spot q = k % 2 ? b : a;
                        simd_double2 normal = k % 2 ? b.in : a.out, slope = k < 2 ? nA : nB;
                        double inset = k < 2 ? insetA : insetB;
                        v[k] = add(q.at + q.inset * fmin(inset, q.limit), k < 2 ? zA : zB, simd_make_double3(normal.x * slope.x, normal.y * slope.x, slope.y));
                    }
                    /* A is towards the front */
                    [m triangle:v[behind ? 2 : 0] :v[behind ? 1 : 2] :v[behind ? 0 : 3]];
                    [m triangle:v[behind ? 2 : 0] :v[3] :v[1]];
                }
            }
    };
    simd_double2 flat = { 1, 0 };
    band(NO, 0, half - front, flat, 0, back - half, flat);
    [m endElement];
    NSData *rings = Rings(profile, flatness);
    const Ring *ring = rings.bytes;
    NSUInteger count = rings.length / sizeof *ring;
    if (front > 0) {
        for (NSUInteger i = 0; i + 1 < count; i++)
            band(NO, ring[i + 1].offset * front, half - front + ring[i + 1].z * front, ring[i + 1].in, ring[i].offset * front, half - front + ring[i].z * front, ring[i].out);
        [m endElement];
    }
    if (back > 0) {
        for (NSUInteger i = 0; i + 1 < count; i++)
            band(YES, ring[i].offset * back, back - half - ring[i].z * back, ring[i].out * simd_make_double2(1, -1),
                 ring[i + 1].offset * back, back - half - ring[i + 1].z * back, ring[i + 1].in * simd_make_double2(1, -1));
        [m endElement];
    }
    return m;
}

#pragma mark - Paths in archives

/* A path as macOS's SceneKit keeps it: its elements, numbered as Core Graphics does, with their points, and its flatness. */
static NSDictionary *PathPlist(NSBezierPath *path)
{
    if (!path) return nil;
    NSMutableArray *elements = [NSMutableArray new];
    __block CGPoint start = CGPointZero;
    __block CGPathElementType last = kCGPathElementMoveToPoint;
    void (^add)(CGPathElementType, const CGPoint *) = ^(CGPathElementType type, const CGPoint *p) {
        static const int counts[] = { 1, 1, 2, 3, 0 };
        NSMutableArray *points = [NSMutableArray new];
        for (int i = 0; i < counts[type]; i++) [points addObject:[NSValue valueWithPoint:p[i]]];
        [elements addObject:@{ @"type": @(type), @"points": points }];
    };
    CGPathApplyWithBlock(path.CGPath, ^(const CGPathElement *e) {
        add(e->type, e->points);
        if (e->type == kCGPathElementMoveToPoint) start = e->points[0];
        last = e->type;
    });
    /* closing moves back to the start */
    if (last == kCGPathElementCloseSubpath) add(kCGPathElementMoveToPoint, &start);
    return @{ @"flatness": @(path.flatness), @"path": elements };
}
static void EncodePath(NSCoder *c, NSBezierPath *path, NSString *key) { if (path) [c encodeObject:PathPlist(path) forKey:key]; }
static NSBezierPath *DecodePath(NSCoder *c, NSString *key)
{
    NSSet *classes = [NSSet setWithObjects:NSDictionary.class, NSArray.class, NSValue.class, NSNumber.class, NSString.class, nil];
    NSDictionary *plist = [c decodeObjectOfClasses:classes forKey:key];
    if (![plist isKindOfClass:NSDictionary.class] || ![plist[@"path"] isKindOfClass:NSArray.class]) return nil;
    NSBezierPath *path = [NSBezierPath bezierPath];
    if ([plist[@"flatness"] isKindOfClass:NSNumber.class]) path.flatness = [plist[@"flatness"] doubleValue];
    for (NSDictionary *e in plist[@"path"]) {
        if (![e isKindOfClass:NSDictionary.class] || ![e[@"type"] isKindOfClass:NSNumber.class]) return nil;
        NSArray *points = [e[@"points"] isKindOfClass:NSArray.class] ? e[@"points"] : @[];
        NSPoint p[3] = { 0 };
        for (NSUInteger i = 0; i < points.count && i < 3; i++) {
            if (![points[i] isKindOfClass:NSValue.class] || strcmp([points[i] objCType], @encode(NSPoint))) return nil;
            p[i] = [points[i] pointValue];
        }
        NSInteger type = [e[@"type"] integerValue];
        NSUInteger needs = type == kCGPathElementAddCurveToPoint ? 3 : type == kCGPathElementAddQuadCurveToPoint ? 2 : type == kCGPathElementCloseSubpath ? 0 : 1;
        /* a line can't come first */
        if (points.count < needs || (type != kCGPathElementMoveToPoint && !path.elementCount)) return nil;
        if (type == kCGPathElementMoveToPoint) [path moveToPoint:p[0]];
        else if (type == kCGPathElementAddLineToPoint) [path lineToPoint:p[0]];
        else if (type == kCGPathElementAddCurveToPoint) [path curveToPoint:p[2] controlPoint1:p[0] controlPoint2:p[1]];
        else if (type == kCGPathElementAddQuadCurveToPoint) [path curveToPoint:p[1] controlPoint:p[0]];
        else if (type == kCGPathElementCloseSubpath) [path closePath];
        else return nil;
    }
    return path;
}

#pragma mark - Shapes

@implementation SCNShape { NSBezierPath *_path, *_chamferProfile; CGFloat _extrusionDepth, _chamferRadius; SCNChamferMode _chamferMode; }
+ (instancetype)shapeWithPath:(NSBezierPath *)path extrusionDepth:(CGFloat)depth
{
    SCNShape *s = [self new];
    s.path = path;
    s.extrusionDepth = depth;
    return s;
}
- (instancetype)init
{
    if ((self = [super init])) _extrusionDepth = 1;
    return self;
}
- (NSBezierPath *)path { return _path; }
- (void)setPath:(NSBezierPath *)path { _path = [path copy]; [self _finchReshape]; }
- (CGFloat)extrusionDepth { return _extrusionDepth; }
- (void)setExtrusionDepth:(CGFloat)depth { _extrusionDepth = depth; [self _finchReshape]; }
- (CGFloat)chamferRadius { return _chamferRadius; }
- (void)setChamferRadius:(CGFloat)radius { _chamferRadius = radius; [self _finchReshape]; }
- (SCNChamferMode)chamferMode { return _chamferMode; }
- (void)setChamferMode:(SCNChamferMode)mode { _chamferMode = mode; [self _finchReshape]; }
- (NSBezierPath *)chamferProfile { return _chamferProfile; }
- (void)setChamferProfile:(NSBezierPath *)profile { _chamferProfile = [profile copy]; [self _finchReshape]; }
+ (NSString *)_finchPrefix { return @""; }
- (FSCNMesh *)_finchMesh
{
    CGFloat flatness = _path ? _path.flatness : 0.6;
    NSArray *outlines = Sort(Flatten(_path.CGPath, flatness));
    return Extrude(@[ outlines ], _extrusionDepth, _chamferRadius, _chamferMode, _chamferProfile.CGPath, flatness);
}
- (instancetype)_finchCopyShape:(SCNGeometry *)to
{
    SCNShape *s = (SCNShape *)to;
    s.path = _path;
    s.extrusionDepth = _extrusionDepth;
    s.chamferRadius = _chamferRadius;
    s.chamferMode = _chamferMode;
    s.chamferProfile = _chamferProfile;
    return s;
}
- (NSString *)description
{
    return [NSString stringWithFormat:@"%@ | path=%@ extrusionDepth=%.3f> ", [super.description substringToIndex:super.description.length - 1], _path, _extrusionDepth];
}
- (void)encodeWithCoder:(NSCoder *)c
{
    [super encodeWithCoder:c];
    EncodePath(c, _path, @"path");
    EncodePath(c, _chamferProfile, @"chamferProfile");
    [c encodeDouble:_extrusionDepth forKey:@"extrusionDepth"];
    [c encodeDouble:_chamferRadius forKey:@"chamferRadius"];
    [c encodeInteger:_chamferMode forKey:@"chamferMode"];
    [c encodeDouble:FLT_MAX forKey:@"discretizedStraightLineMaxLength"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
    if (!(self = [super initWithCoder:c])) return nil;
    _path = DecodePath(c, @"path");
    _chamferProfile = DecodePath(c, @"chamferProfile");
    _extrusionDepth = [c decodeDoubleForKey:@"extrusionDepth"];
    _chamferRadius = [c decodeDoubleForKey:@"chamferRadius"];
    _chamferMode = [c decodeIntegerForKey:@"chamferMode"];
    return self;
}
@end

#pragma mark - Text

@implementation SCNText {
    id _string;
    NSFont *_font;
    CGFloat _extrusionDepth, _chamferRadius, _flatness;
    NSBezierPath *_chamferProfile;
    CGRect _containerFrame;
    BOOL _hasFrame;
}
@synthesize wrapped = _wrapped, truncationMode = _truncationMode, alignmentMode = _alignmentMode, chamferSegmentCount = _chamferSegmentCount;
+ (instancetype)textWithString:(id)string extrusionDepth:(CGFloat)depth
{
    SCNText *t = [self new];
    t.string = string;
    t.extrusionDepth = depth;
    return t;
}
- (instancetype)init
{
    if ((self = [super init])) {
        _flatness = 0.6;
        _truncationMode = @"none";
        _alignmentMode = @"natural";
        _chamferSegmentCount = 1;
    }
    return self;
}
+ (NSString *)_finchPrefix { return @""; }
- (id)string { return _string; }
- (void)setString:(id)string { _string = [string copy]; [self _finchReshape]; }
- (NSFont *)font
{
    if (_font) return _font;
    if ([_string isKindOfClass:NSAttributedString.class] && [_string length]) {
        NSFont *font = [_string attribute:NSFontAttributeName atIndex:0 effectiveRange:NULL];
        if (font) return font;
    }
    return [NSFont fontWithName:@"Helvetica" size:36];
}
- (void)setFont:(NSFont *)font { _font = font; [self _finchReshape]; }
- (CGFloat)extrusionDepth { return _extrusionDepth; }
- (void)setExtrusionDepth:(CGFloat)depth { _extrusionDepth = depth; [self _finchReshape]; }
- (CGFloat)chamferRadius { return _chamferRadius; }
- (void)setChamferRadius:(CGFloat)radius { _chamferRadius = radius; [self _finchReshape]; }
- (CGFloat)flatness { return _flatness; }
- (void)setFlatness:(CGFloat)flatness { _flatness = flatness; [self _finchReshape]; }
- (NSBezierPath *)chamferProfile { return _chamferProfile; }
- (void)setChamferProfile:(NSBezierPath *)profile { _chamferProfile = [profile copy]; [self _finchReshape]; }
- (void)setWrapped:(BOOL)wrapped { _wrapped = wrapped; [self _finchReshape]; }
- (void)setTruncationMode:(NSString *)mode { _truncationMode = [mode copy]; [self _finchReshape]; }
- (void)setAlignmentMode:(NSString *)mode { _alignmentMode = [mode copy]; [self _finchReshape]; }
- (CGRect)containerFrame { return _containerFrame; }
- (void)setContainerFrame:(CGRect)frame { _containerFrame = frame; _hasFrame = YES; [self _finchReshape]; }
- (CGSize)textSize
{
    SCNVector3 low, high;
    [self getBoundingBoxMin:&low max:&high];
    return CGSizeMake(high.x - low.x, high.y - low.y);
}

static void AddLine(NSMutableArray *parts, CTLineRef line, CGPoint origin, double flatness)
{
    for (id each in (__bridge NSArray *)CTLineGetGlyphRuns(line)) {
        CTRunRef run = (__bridge CTRunRef)each;
        CTFontRef font = (CTFontRef)CFDictionaryGetValue(CTRunGetAttributes(run), kCTFontAttributeName);
        CFIndex count = CTRunGetGlyphCount(run);
        if (!font || !count) continue;
        NSMutableData *glyphData = [NSMutableData dataWithLength:(NSUInteger)count * sizeof(CGGlyph)], *positionData = [NSMutableData dataWithLength:(NSUInteger)count * sizeof(CGPoint)];
        CGGlyph *glyphs = glyphData.mutableBytes;
        CGPoint *positions = positionData.mutableBytes;
        CTRunGetGlyphs(run, CFRangeMake(0, 0), glyphs);
        CTRunGetPositions(run, CFRangeMake(0, 0), positions);
        for (CFIndex i = 0; i < count; i++) {
            CGAffineTransform move = CGAffineTransformMakeTranslation(origin.x + positions[i].x, origin.y + positions[i].y);
            CGPathRef path = CTFontCreatePathForGlyph(font, glyphs[i], &move);
            if (!path) continue;
            NSArray *outlines = Sort(Flatten(path, flatness));
            if (outlines.count) [parts addObject:outlines];
            CGPathRelease(path);
        }
    }
}

- (NSArray *)_finchParts
{
    NSMutableArray *parts = [NSMutableArray new];
    NSMutableAttributedString *text;
    if ([_string isKindOfClass:NSAttributedString.class]) text = [_string mutableCopy];
    else if (_string) text = [[NSMutableAttributedString alloc] initWithString:_string attributes:@{ NSFontAttributeName: self.font }];
    if (!text.length) return parts;
    BOOL wrapped = _wrapped && _hasFrame;
    if (wrapped && ![_alignmentMode isEqual:@"natural"]) {
        NSDictionary *modes = @{ @"left": @(kCTTextAlignmentLeft), @"right": @(kCTTextAlignmentRight), @"center": @(kCTTextAlignmentCenter), @"justified": @(kCTTextAlignmentJustified) };
        CTTextAlignment alignment = (CTTextAlignment)[modes[_alignmentMode ?: @""] ?: @(kCTTextAlignmentNatural) intValue];
        CTParagraphStyleSetting setting = { kCTParagraphStyleSpecifierAlignment, sizeof alignment, &alignment };
        CTParagraphStyleRef style = CTParagraphStyleCreate(&setting, 1);
        [text addAttribute:(__bridge NSString *)kCTParagraphStyleAttributeName value:(__bridge id)style range:NSMakeRange(0, text.length)];
        CFRelease(style);
    }
    CTFramesetterRef setter = CTFramesetterCreateWithAttributedString((__bridge CFAttributedStringRef)text);
    if (!setter) return parts;
    CGRect frame = _containerFrame;
    if (!_hasFrame) frame = (CGRect){ CGPointZero, CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRangeMake(0, 0), NULL, CGSizeMake(CGFLOAT_MAX, CGFLOAT_MAX), NULL) };
    CGFloat width = frame.size.width;
    /* lines that aren't wrapped are as long as they are */
    if (!wrapped) frame.size.width = 1e7;
    CGPathRef path = CGPathCreateWithRect(frame, NULL);
    CTFrameRef laid = CTFramesetterCreateFrame(setter, CFRangeMake(0, 0), path, NULL);
    CGPathRelease(path);
    CFRelease(setter);
    if (!laid) return parts;
    NSArray *lines = (__bridge NSArray *)CTFrameGetLines(laid);
    NSMutableData *originData = [NSMutableData dataWithLength:MAX(lines.count, 1u) * sizeof(CGPoint)];
    CGPoint *origins = originData.mutableBytes;
    CTFrameGetLineOrigins(laid, CFRangeMake(0, 0), origins);
    NSUInteger cut = [@[ @"start", @"end", @"middle" ] indexOfObject:_truncationMode ?: @""];
    for (NSUInteger i = 0; i < lines.count; i++) {
        CTLineRef line = (__bridge CTLineRef)lines[i], shorter = NULL;
        if (!wrapped && _hasFrame && cut != NSNotFound && CTLineGetTypographicBounds(line, NULL, NULL, NULL) > width) {
            NSDictionary *attributes = [text attributesAtIndex:0 effectiveRange:NULL];
            CTLineRef token = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)[[NSAttributedString alloc] initWithString:@"\u2026" attributes:attributes]);
            shorter = CTLineCreateTruncatedLine(line, width, (CTLineTruncationType)cut, token);
            CFRelease(token);
        }
        AddLine(parts, shorter ?: line, CGPointMake(frame.origin.x + origins[i].x, frame.origin.y + origins[i].y), _flatness);
        if (shorter) CFRelease(shorter);
    }
    CFRelease(laid);
    return parts;
}
- (FSCNMesh *)_finchMesh
{
    NSArray *parts = [self _finchParts];
    if (!parts.count) {
        FSCNMesh *none = [FSCNMesh new];
        none->separate = YES;
        return none;
    }
    return Extrude(parts, _extrusionDepth, _chamferRadius, SCNChamferModeBoth, _chamferProfile.CGPath, _flatness);
}
- (instancetype)_finchCopyShape:(SCNGeometry *)to
{
    SCNText *t = (SCNText *)to;
    t.string = _string;
    t.font = _font;
    t.extrusionDepth = _extrusionDepth;
    t.chamferRadius = _chamferRadius;
    t.chamferSegmentCount = _chamferSegmentCount;
    t.chamferProfile = _chamferProfile;
    t.flatness = _flatness;
    t.wrapped = _wrapped;
    t.truncationMode = _truncationMode;
    t.alignmentMode = _alignmentMode;
    if (_hasFrame) t.containerFrame = _containerFrame;
    return t;
}
- (NSString *)description
{
    return [NSString stringWithFormat:@"%@ | string=%@ extrusionDepth=%.3f> ", [super.description substringToIndex:super.description.length - 1], _string, _extrusionDepth];
}

static NSArray *Alignments(void) { return @[ @"natural", @"left", @"right", @"center", @"justified" ]; }
static NSArray *Truncations(void) { return @[ @"none", @"start", @"end", @"middle" ]; }
static id Unarchive(NSCoder *c, NSString *key, Class class)
{
    NSData *data = [c decodeObjectOfClass:NSData.class forKey:key];
    return [data isKindOfClass:NSData.class] ? [NSKeyedUnarchiver unarchivedObjectOfClass:class fromData:data error:NULL] : nil;
}
- (void)encodeWithCoder:(NSCoder *)c
{
    [super encodeWithCoder:c];
    if (_string) [c encodeObject:[NSKeyedArchiver archivedDataWithRootObject:_string requiringSecureCoding:NO error:NULL] forKey:@"string"];
    [c encodeObject:[NSKeyedArchiver archivedDataWithRootObject:self.font requiringSecureCoding:NO error:NULL] forKey:@"font"];
    EncodePath(c, _chamferProfile, @"chamferProfile");
    [c encodeDouble:_extrusionDepth forKey:@"extrusionDepth"];
    [c encodeDouble:_chamferRadius forKey:@"chamferRadius"];
    [c encodeDouble:_flatness forKey:@"flatness"];
    [c encodeDouble:FLT_MAX forKey:@"discretizedStraightLineMaxLength"];
    [c encodeBool:_wrapped forKey:@"wrapped"];
    [c encodeBool:_hasFrame forKey:@"useCustomContainerFrame"];
    [c encodeRect:_containerFrame forKey:@"customContainerFrame"];
    NSUInteger alignment = [Alignments() indexOfObject:_alignmentMode ?: @""], truncation = [Truncations() indexOfObject:_truncationMode ?: @""];
    [c encodeInteger:alignment == NSNotFound ? 0 : (NSInteger)alignment forKey:@"alignmentMode"];
    [c encodeInteger:truncation == NSNotFound ? 0 : (NSInteger)truncation forKey:@"truncationMode"];
    [c encodeBool:NO forKey:@"_wantsSeparateGeometryElements"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
    if (!(self = [super initWithCoder:c])) return nil;
    _string = Unarchive(c, @"string", NSString.class) ?: Unarchive(c, @"string", NSAttributedString.class);
    _font = Unarchive(c, @"font", NSFont.class);
    _chamferProfile = DecodePath(c, @"chamferProfile");
    _extrusionDepth = [c decodeDoubleForKey:@"extrusionDepth"];
    _chamferRadius = [c decodeDoubleForKey:@"chamferRadius"];
    if ([c containsValueForKey:@"flatness"]) _flatness = [c decodeDoubleForKey:@"flatness"];
    _wrapped = [c decodeBoolForKey:@"wrapped"];
    _hasFrame = [c decodeBoolForKey:@"useCustomContainerFrame"];
    _containerFrame = [c decodeRectForKey:@"customContainerFrame"];
    NSUInteger alignment = (NSUInteger)[c decodeIntegerForKey:@"alignmentMode"], truncation = (NSUInteger)[c decodeIntegerForKey:@"truncationMode"];
    _alignmentMode = Alignments()[alignment < Alignments().count ? alignment : 0];
    _truncationMode = Truncations()[truncation < Truncations().count ? truncation : 0];
    return self;
}
@end
