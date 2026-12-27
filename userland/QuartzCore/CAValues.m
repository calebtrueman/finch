/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What an animation makes of its values at a time: the timing (begin, speed, repeats, fill),
 * the property animations' interpolation, and the parts of structures key paths name.
 * userland/tests/ca-animation-test.m compares all of it with Core Animation.
 */
#import "CAPlay_Finch.h"
#include <math.h>

#pragma mark Transforms, taken apart

typedef struct {
    double t[3], s[3], shear[3], q[4], p[4];
} Parts;

static double dot3(const double *a, const double *b) { return a[0] * b[0] + a[1] * b[1] + a[2] * b[2]; }

/* Scale, then shear, rotation (a quaternion) and translation; NO for a matrix that flattens. */
static BOOL
take_apart(CATransform3D m, Parts *out)
{
    if (m.m44 == 0) return NO;
    double *all = (double *)&m;
    double w = m.m44;
    for (int i = 0; i < 16; i++) all[i] /= w;
    CATransform3D linear = m;
    linear.m14 = linear.m24 = linear.m34 = 0;
    linear.m44 = 1;
    double r[3][3] = {{m.m11, m.m12, m.m13}, {m.m21, m.m22, m.m23}, {m.m31, m.m32, m.m33}};
    double det = r[0][0] * (r[1][1] * r[2][2] - r[1][2] * r[2][1]) - r[0][1] * (r[1][0] * r[2][2] - r[1][2] * r[2][0]) +
                 r[0][2] * (r[1][0] * r[2][1] - r[1][1] * r[2][0]);
    if (fabs(det) < 1e-12) return NO;
    /* perspective: what's left of the last column once the linear part is undone */
    if (m.m14 || m.m24 || m.m34) {
        CATransform3D inv = CATransform3DInvert(linear);
        double v[4] = {m.m14, m.m24, m.m34, m.m44};
        const double *n = (const double *)&inv;
        for (int i = 0; i < 4; i++) out->p[i] = v[0] * n[i * 4] + v[1] * n[i * 4 + 1] + v[2] * n[i * 4 + 2] + v[3] * n[i * 4 + 3];
    } else {
        out->p[0] = out->p[1] = out->p[2] = 0, out->p[3] = 1;
    }
    out->t[0] = m.m41, out->t[1] = m.m42, out->t[2] = m.m43;
    out->s[0] = sqrt(dot3(r[0], r[0]));
    for (int i = 0; i < 3; i++) r[0][i] /= out->s[0];
    out->shear[0] = dot3(r[0], r[1]);
    for (int i = 0; i < 3; i++) r[1][i] -= r[0][i] * out->shear[0];
    out->s[1] = sqrt(dot3(r[1], r[1]));
    for (int i = 0; i < 3; i++) r[1][i] /= out->s[1];
    out->shear[0] /= out->s[1];
    out->shear[1] = dot3(r[0], r[2]);
    for (int i = 0; i < 3; i++) r[2][i] -= r[0][i] * out->shear[1];
    out->shear[2] = dot3(r[1], r[2]);
    for (int i = 0; i < 3; i++) r[2][i] -= r[1][i] * out->shear[2];
    out->s[2] = sqrt(dot3(r[2], r[2]));
    for (int i = 0; i < 3; i++) r[2][i] /= out->s[2];
    out->shear[1] /= out->s[2], out->shear[2] /= out->s[2];
    if (det < 0)
        for (int i = 0; i < 3; i++) {
            out->s[i] = -out->s[i];
            for (int k = 0; k < 3; k++) r[i][k] = -r[i][k];
        }
    double tr = r[0][0] + r[1][1] + r[2][2], *q = out->q;
    if (tr > 0) {
        double k = 2 * sqrt(tr + 1);
        q[3] = k / 4, q[0] = (r[1][2] - r[2][1]) / k, q[1] = (r[2][0] - r[0][2]) / k, q[2] = (r[0][1] - r[1][0]) / k;
    } else if (r[0][0] > r[1][1] && r[0][0] > r[2][2]) {
        double k = 2 * sqrt(1 + r[0][0] - r[1][1] - r[2][2]);
        q[0] = k / 4, q[3] = (r[1][2] - r[2][1]) / k, q[1] = (r[0][1] + r[1][0]) / k, q[2] = (r[2][0] + r[0][2]) / k;
    } else if (r[1][1] > r[2][2]) {
        double k = 2 * sqrt(1 + r[1][1] - r[0][0] - r[2][2]);
        q[1] = k / 4, q[3] = (r[2][0] - r[0][2]) / k, q[0] = (r[0][1] + r[1][0]) / k, q[2] = (r[1][2] + r[2][1]) / k;
    } else {
        double k = 2 * sqrt(1 + r[2][2] - r[0][0] - r[1][1]);
        q[2] = k / 4, q[3] = (r[0][1] - r[1][0]) / k, q[0] = (r[2][0] + r[0][2]) / k, q[1] = (r[1][2] + r[2][1]) / k;
    }
    return YES;
}

static CATransform3D
put_together(const Parts *p)
{
    double x = p->q[0], y = p->q[1], z = p->q[2], w = p->q[3];
    CATransform3D rotation = CATransform3DIdentity;
    rotation.m11 = 1 - 2 * (y * y + z * z), rotation.m12 = 2 * (x * y + w * z), rotation.m13 = 2 * (x * z - w * y);
    rotation.m21 = 2 * (x * y - w * z), rotation.m22 = 1 - 2 * (x * x + z * z), rotation.m23 = 2 * (y * z + w * x);
    rotation.m31 = 2 * (x * z + w * y), rotation.m32 = 2 * (y * z - w * x), rotation.m33 = 1 - 2 * (x * x + y * y);
    CATransform3D shear = CATransform3DIdentity;
    shear.m21 = p->shear[0], shear.m31 = p->shear[1], shear.m32 = p->shear[2];
    CATransform3D m = CATransform3DConcat(CATransform3DMakeScale(p->s[0], p->s[1], p->s[2]), CATransform3DConcat(shear, rotation));
    m.m41 = p->t[0], m.m42 = p->t[1], m.m43 = p->t[2];
    if (p->p[0] || p->p[1] || p->p[2] || p->p[3] != 1) {
        CATransform3D perspective = CATransform3DIdentity;
        perspective.m14 = p->p[0], perspective.m24 = p->p[1], perspective.m34 = p->p[2], perspective.m44 = p->p[3];
        m = CATransform3DConcat(m, perspective);
    }
    return m;
}

static CATransform3D
mix_transforms(CATransform3D a, CATransform3D b, double x)
{
    Parts p, q, r;
    if (!take_apart(a, &p) || !take_apart(b, &q)) {
        const double *m = (const double *)&a, *n = (const double *)&b;
        CATransform3D out;
        for (int i = 0; i < 16; i++) ((double *)&out)[i] = m[i] + (n[i] - m[i]) * x;
        return out;
    }
    for (int i = 0; i < 3; i++) {
        r.t[i] = p.t[i] + (q.t[i] - p.t[i]) * x;
        r.s[i] = p.s[i] + (q.s[i] - p.s[i]) * x;
        r.shear[i] = p.shear[i] + (q.shear[i] - p.shear[i]) * x;
    }
    double d = 0;
    for (int i = 0; i < 4; i++) {
        r.p[i] = p.p[i] + (q.p[i] - p.p[i]) * x;
        d += p.q[i] * q.q[i];
    }
    double sign = d < 0 ? -1 : 1, k = 1 - x, l = x;
    d = MIN(fabs(d), 1);
    if (d < 0.99999) {
        double angle = acos(d);
        k = sin((1 - x) * angle) / sin(angle), l = sin(x * angle) / sin(angle);
    }
    double n = 0;
    for (int i = 0; i < 4; i++) r.q[i] = k * p.q[i] + sign * l * q.q[i], n += r.q[i] * r.q[i];
    n = sqrt(n);
    for (int i = 0; i < 4; i++) r.q[i] /= n;
    return put_together(&r);
}

#pragma mark Key paths' parts

static BOOL
is_transform(id v)
{
    return [v isKindOfClass:[NSValue class]] && !strncmp([v objCType], "{CATransform3D=", 15);
}

/* The rotations about x, y and z, applied in that order, of a transform. */
static void
angles_of(const Parts *p, double out[3])
{
    Parts only = {.s = {1, 1, 1}, .p = {0, 0, 0, 1}};
    memcpy(only.q, p->q, sizeof only.q);
    CATransform3D m = put_together(&only);
    double sy = MAX(-1, MIN(1, -m.m13));
    out[1] = asin(sy);
    if (fabs(sy) < 0.999999) {
        out[0] = atan2(m.m23, m.m33);
        out[2] = atan2(m.m12, m.m11);
    } else {
        out[0] = 0;
        out[2] = atan2(-m.m21, m.m22);
    }
}

static void
set_angles(Parts *p, const double a[3])
{
    CATransform3D m = CATransform3DConcat(CATransform3DConcat(CATransform3DMakeRotation(a[0], 1, 0, 0), CATransform3DMakeRotation(a[1], 0, 1, 0)),
                                          CATransform3DMakeRotation(a[2], 0, 0, 1));
    Parts r;
    if (take_apart(m, &r)) memcpy(p->q, r.q, sizeof p->q);
}

static int
axis(NSString *s)
{
    return [s isEqualToString:@"x"] ? 0 : [s isEqualToString:@"y"] ? 1 : [s isEqualToString:@"z"] ? 2 : -1;
}

static const struct {
    NSString *name;
    int first, count;
} parts_of_rect[] = {{@"origin", 0, 2}, {@"size", 2, 2}, {@"origin.x", 0, 1}, {@"origin.y", 1, 1}, {@"size.width", 2, 1}, {@"size.height", 3, 1}},
  parts_of_pair[] = {{@"x", 0, 1}, {@"y", 1, 1}, {@"width", 0, 1}, {@"height", 1, 1}};

/* Where a part is in a point, size or rectangle. */
static BOOL
find_part(id value, NSString *part, int *first, int *count)
{
    if (![value isKindOfClass:[NSValue class]] || [value isKindOfClass:[NSNumber class]]) return NO;
    const char *type = [value objCType];
    if (!strncmp(type, "{CGRect=", 8) || !strncmp(type, "{_NSRect=", 9)) {
        for (size_t i = 0; i < sizeof parts_of_rect / sizeof *parts_of_rect; i++)
            if ([part isEqualToString:parts_of_rect[i].name]) return *first = parts_of_rect[i].first, *count = parts_of_rect[i].count, YES;
    } else if (!strncmp(type, "{CGPoint=", 9) || !strncmp(type, "{CGSize=", 8) || !strncmp(type, "{_NSPoint=", 10) || !strncmp(type, "{_NSSize=", 9)) {
        for (size_t i = 0; i < sizeof parts_of_pair / sizeof *parts_of_pair; i++)
            if ([part isEqualToString:parts_of_pair[i].name]) return *first = parts_of_pair[i].first, *count = 1, YES;
    }
    return NO;
}

id
FinchValuePart(id value, NSString *part)
{
    if (is_transform(value)) {
        Parts p;
        if (!take_apart([value CATransform3DValue], &p)) return nil;
        NSArray *names = [part componentsSeparatedByString:@"."];
        int a = [names count] > 1 ? axis(names[1]) : -1;
        if ([names[0] isEqualToString:@"translation"])
            return a >= 0 ? @(p.t[a]) : [NSValue valueWithSize:NSMakeSize(p.t[0], p.t[1])];
        if ([names[0] isEqualToString:@"scale"])
            return @(a >= 0 ? p.s[a] : (p.s[0] + p.s[1] + p.s[2]) / 3);
        if ([names[0] isEqualToString:@"rotation"]) {
            double angles[3];
            angles_of(&p, angles);
            return @(angles[a >= 0 ? a : 2]);
        }
        return nil;
    }
    int first, count;
    if (!find_part(value, part, &first, &count)) return nil;
    double d[4] = {0};
    [value getValue:d];
    if (count == 1) return @(d[first]);
    return first ? [NSValue valueWithSize:NSMakeSize(d[2], d[3])] : [NSValue valueWithPoint:NSMakePoint(d[0], d[1])];
}

id
FinchValueBySettingPart(id value, NSString *part, id v)
{
    if (is_transform(value)) {
        Parts p;
        if (!take_apart([value CATransform3DValue], &p)) take_apart(CATransform3DIdentity, &p);
        NSArray *names = [part componentsSeparatedByString:@"."];
        int a = [names count] > 1 ? axis(names[1]) : -1;
        if ([names[0] isEqualToString:@"translation"]) {
            if (a >= 0) {
                p.t[a] = [v doubleValue];
            } else if (![v isKindOfClass:[NSNumber class]] && [v isKindOfClass:[NSValue class]]) {
                double d[4] = {0};
                NSUInteger size = 0;
                NSGetSizeAndAlignment([v objCType], &size, NULL);
                if (size <= sizeof d) [v getValue:d];
                p.t[0] = d[0], p.t[1] = d[1];
            }
        } else if ([names[0] isEqualToString:@"scale"]) {
            for (int i = 0; i < 3; i++)
                if (a < 0 || a == i) p.s[i] = [v doubleValue];
        } else if ([names[0] isEqualToString:@"rotation"]) {
            double angles[3];
            angles_of(&p, angles);
            angles[a >= 0 ? a : 2] = [v doubleValue];
            set_angles(&p, angles);
        } else {
            return nil;
        }
        return [NSValue valueWithCATransform3D:put_together(&p)];
    }
    int first, count;
    if (!find_part(value, part, &first, &count)) return nil;
    double d[4] = {0}, e[4] = {0};
    [value getValue:d];
    if ([v isKindOfClass:[NSNumber class]]) {
        e[0] = [v doubleValue];
    } else {
        NSUInteger size = 0;
        NSGetSizeAndAlignment([v objCType], &size, NULL);
        if (size > sizeof e) return nil;
        [v getValue:e];
    }
    for (int i = 0; i < count; i++) d[first + i] = e[i];
    return [NSValue valueWithBytes:d objCType:[value objCType]];
}

#pragma mark Between two values

/* A structure of doubles only (points, rectangles): how many, or 0. */
static NSUInteger
doubles_in(id v, double *d, NSUInteger most)
{
    if (![v isKindOfClass:[NSValue class]] || [v isKindOfClass:[NSNumber class]]) return 0;
    const char *type = [v objCType];
    NSUInteger n = 0;
    BOOL name = NO;
    for (const char *p = type; *p; p++) {
        if (*p == '{') name = YES;
        else if (*p == '=') name = NO;
        else if (name || *p == '}') continue;
        else if (*p == 'd') n++;
        else return 0;
    }
    if (!n || n > most) return 0;
    [v getValue:d];
    return n;
}

static BOOL is_cf(id v, CFTypeID type) { return v && CFGetTypeID((CFTypeRef)v) == type; }

static CGColorRef
in_srgb(CGColorRef c)
{
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceExtendedSRGB);
    CGColorRef out = CGColorCreateCopyByMatchingToColorSpace(space, kCGRenderingIntentDefault, c, NULL);
    CGColorSpaceRelease(space);
    return out;
}

typedef struct {
    double *d;
    size_t n, room;
    BOOL write;
    CGMutablePathRef out;
    char *types;
    size_t elements;
} PathPoints;

static void
collect(void *info, const CGPathElement *e)
{
    static const int counts[] = {1, 1, 2, 3, 0};
    PathPoints *p = info;
    int n = counts[e->type];
    if (p->n + 6 > p->room) {
        p->room = p->room * 2 + 64;
        p->d = realloc(p->d, p->room * sizeof *p->d);
        p->types = realloc(p->types, p->room);
    }
    p->types[p->elements++] = (char)e->type;
    for (int i = 0; i < n; i++) p->d[p->n++] = e->points[i].x, p->d[p->n++] = e->points[i].y;
}

static id
mix_paths(CGPathRef a, CGPathRef b, double x)
{
    PathPoints p = {0}, q = {0};
    CGPathApply(a, &p, collect);
    CGPathApply(b, &q, collect);
    CGMutablePathRef out = NULL;
    if (p.elements && p.elements == q.elements && !memcmp(p.types, q.types, p.elements)) {
        out = CGPathCreateMutable();
        const double *d = p.d;
        for (size_t i = 0; i < p.n; i++) p.d[i] += (q.d[i] - p.d[i]) * x;
        for (size_t i = 0; i < p.elements; i++) switch (p.types[i]) {
            case kCGPathElementMoveToPoint: CGPathMoveToPoint(out, NULL, d[0], d[1]), d += 2; break;
            case kCGPathElementAddLineToPoint: CGPathAddLineToPoint(out, NULL, d[0], d[1]), d += 2; break;
            case kCGPathElementAddQuadCurveToPoint: CGPathAddQuadCurveToPoint(out, NULL, d[0], d[1], d[2], d[3]), d += 4; break;
            case kCGPathElementAddCurveToPoint: CGPathAddCurveToPoint(out, NULL, d[0], d[1], d[2], d[3], d[4], d[5]), d += 6; break;
            default: CGPathCloseSubpath(out); break;
        }
    }
    free(p.d), free(p.types), free(q.d), free(q.types);
    return out ? [(id)out autorelease] : (id)(x < 0.5 ? a : b);
}

/* The value x of the way from a to b (x may be outside 0...1). */
static id
mix(id a, id b, double x)
{
    if (!a || !b || x == 0) return a ?: x < 0.5 ? a : b;
    if ([a isKindOfClass:[NSNumber class]] && [b isKindOfClass:[NSNumber class]])
        return @([a doubleValue] + ([b doubleValue] - [a doubleValue]) * x);
    if (is_transform(a) && is_transform(b))
        return [NSValue valueWithCATransform3D:mix_transforms([a CATransform3DValue], [b CATransform3DValue], x)];
    double d[16], e[16];
    NSUInteger n = doubles_in(a, d, 16);
    if (n && doubles_in(b, e, 16) == n) {
        for (NSUInteger i = 0; i < n; i++) d[i] += (e[i] - d[i]) * x;
        return [NSValue valueWithBytes:d objCType:[a objCType]];
    }
    if (is_cf(a, CGColorGetTypeID()) && is_cf(b, CGColorGetTypeID())) {
        CGColorRef p = in_srgb((CGColorRef)a), q = in_srgb((CGColorRef)b), out = NULL;
        if (p && q && CGColorGetNumberOfComponents(p) == 4 && CGColorGetNumberOfComponents(q) == 4) {
            const CGFloat *m = CGColorGetComponents(p), *o = CGColorGetComponents(q);
            CGFloat c[4];
            for (int i = 0; i < 4; i++) c[i] = m[i] + (o[i] - m[i]) * x;
            out = CGColorCreate(CGColorGetColorSpace(p), c);
        }
        CGColorRelease(p), CGColorRelease(q);
        return out ? [(id)out autorelease] : x < 0.5 ? a : b;
    }
    if (is_cf(a, CGPathGetTypeID()) && is_cf(b, CGPathGetTypeID())) return mix_paths((CGPathRef)a, (CGPathRef)b, x);
    if ([a isKindOfClass:[NSArray class]] && [b isKindOfClass:[NSArray class]] && [a count] == [b count]) {
        NSMutableArray *out = [NSMutableArray arrayWithCapacity:[a count]];
        for (NSUInteger i = 0; i < [a count]; i++) [out addObject:mix(a[i], b[i], x)];
        return out;
    }
    return x < 0.5 ? a : b;
}

/* a + b * k, for values that add. */
static id
plus(id a, id b, double k)
{
    if (!a || !b) return a ?: b;
    if ([a isKindOfClass:[NSNumber class]] && [b isKindOfClass:[NSNumber class]]) return @([a doubleValue] + [b doubleValue] * k);
    if (is_transform(a) && is_transform(b)) {
        CATransform3D m = [a CATransform3DValue], n = [b CATransform3DValue];
        return [NSValue valueWithCATransform3D:CATransform3DConcat(k < 0 ? CATransform3DInvert(n) : n, m)];
    }
    double d[16], e[16];
    NSUInteger n = doubles_in(a, d, 16);
    if (!n || doubles_in(b, e, 16) != n) return a;
    for (NSUInteger i = 0; i < n; i++) d[i] += e[i] * k;
    return [NSValue valueWithBytes:d objCType:[a objCType]];
}

static double
distance(id a, id b)
{
    if ([a isKindOfClass:[NSNumber class]]) return fabs([b doubleValue] - [a doubleValue]);
    double d[16], e[16], sum = 0;
    NSUInteger n = doubles_in(a, d, 16);
    if (!n || doubles_in(b, e, 16) != n) return 1;
    for (NSUInteger i = 0; i < n; i++) sum += (e[i] - d[i]) * (e[i] - d[i]);
    return sqrt(sum);
}

#pragma mark Timing

@interface CAMediaTimingFunction (FinchPlay)
- (float)_solveForInput:(float)x;
@end

/* (a curve that overshoots is held to its ends, as Core Animation's) */
static double
eased(CAMediaTimingFunction *f, double x)
{
    if (!f) return x;
    return MAX(0, MIN(1, [f _solveForInput:(float)x]));
}

static double
length_of(CAAnimation *a)
{
    double d = [a duration];
    return d > 0 ? d : 0.25;
}

/* How long it runs, in its own time. */
double
FinchAnimationTotal(CAAnimation *a)
{
    double cycle = length_of(a) * ([a autoreverses] ? 2 : 1);
    if ([a repeatDuration] > 0) return [a repeatDuration];
    return [a repeatCount] > 0 ? [a repeatCount] * cycle : cycle;
}

/* Where an animation is at its layer's (or group's) time: seconds into its cycle, and how
   many cycles are behind it. NO if it has no effect then. */
static BOOL
place(CAAnimation *a, double time, double *into, double *cycles)
{
    double duration = length_of(a), cycle = duration * ([a autoreverses] ? 2 : 1), total = FinchAnimationTotal(a), speed = [a speed];
    double elapsed = (time - [a beginTime]) * fabs(speed);
    NSString *fill = [a fillMode];
    if (time < [a beginTime]) {
        if (![fill isEqualToString:kCAFillModeBackwards] && ![fill isEqualToString:kCAFillModeBoth]) return NO;
        elapsed = 0;
    } else if (elapsed > total) {
        if (![fill isEqualToString:kCAFillModeForwards] && ![fill isEqualToString:kCAFillModeBoth]) return NO;
        elapsed = total;
    }
    double u = speed < 0 ? total - elapsed : elapsed;
    if ([a timeOffset]) u = fmod(u + [a timeOffset], total);
    double n = floor(u / cycle), f = u - n * cycle;
    if (u > 0 && u >= total && f == 0) n -= 1, f = cycle;
    if (f > duration) f = cycle - f;
    *into = f, *cycles = n;
    return YES;
}

/* As Core Animation's: an underdamped spring swings; one damped more is taken as critical,
   unless it may be overdamped. */
static double
spring(CASpringAnimation *a, double t)
{
    double m = [a mass], k = [a stiffness], c = [a damping], v = [a initialVelocity];
    if (m <= 0 || k <= 0) return 1;
    double w0 = sqrt(k / m), zw = c / (2 * m);
    if (zw < w0) {
        double wd = sqrt(w0 * w0 - zw * zw);
        return 1 - exp(-zw * t) * (cos(wd * t) + (zw - v) / wd * sin(wd * t));
    }
    if (zw > w0 && [a allowsOverdamping]) {
        double wd = sqrt(zw * zw - w0 * w0);
        return 1 - exp(-zw * t) * (cosh(wd * t) - (zw + v) / wd * sinh(wd * t));
    }
    return 1 - exp(-w0 * t) * (1 + (w0 - v) * t);
}

#pragma mark Keyframes

typedef struct {
    CGPoint p[4];
    double length;
} Segment;
typedef struct {
    Segment *s;
    size_t n;
    CGPoint start, now;
} Segments;

static CGPoint
on_segment(const Segment *s, double t)
{
    double u = 1 - t, a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t;
    return CGPointMake(a * s->p[0].x + b * s->p[1].x + c * s->p[2].x + d * s->p[3].x, a * s->p[0].y + b * s->p[1].y + c * s->p[2].y + d * s->p[3].y);
}

static void
add_segment(Segments *all, CGPoint a, CGPoint b, CGPoint c)
{
    all->s = realloc(all->s, (all->n + 1) * sizeof *all->s);
    Segment *s = &all->s[all->n++];
    s->p[0] = all->now, s->p[1] = a, s->p[2] = b, s->p[3] = c;
    s->length = 0;
    CGPoint last = all->now;
    for (int i = 1; i <= 64; i++) {
        CGPoint q = on_segment(s, i / 64.0);
        s->length += hypot(q.x - last.x, q.y - last.y);
        last = q;
    }
    all->now = c;
}

static CGPoint
toward(CGPoint a, CGPoint b, double x)
{
    return CGPointMake(a.x + (b.x - a.x) * x, a.y + (b.y - a.y) * x);
}

static void
add_element(void *info, const CGPathElement *e)
{
    Segments *all = info;
    CGPoint from = all->now, to;
    switch (e->type) {
    case kCGPathElementMoveToPoint: all->start = all->now = e->points[0]; break;
    case kCGPathElementAddLineToPoint:
        to = e->points[0];
        add_segment(all, toward(from, to, 1 / 3.0), toward(from, to, 2 / 3.0), to);
        break;
    case kCGPathElementAddQuadCurveToPoint:
        to = e->points[1];
        add_segment(all, toward(from, e->points[0], 2 / 3.0), toward(to, e->points[0], 2 / 3.0), to);
        break;
    case kCGPathElementAddCurveToPoint: add_segment(all, e->points[0], e->points[1], e->points[2]); break;
    case kCGPathElementCloseSubpath:
        to = all->start;
        if (!CGPointEqualToPoint(from, to)) add_segment(all, toward(from, to, 1 / 3.0), toward(from, to, 2 / 3.0), to);
        break;
    }
}

/* De Casteljau's: the control points of a segment's part from t0 to t1. */
static void
cut(const Segment *s, double t0, double t1, CGPoint out[4])
{
    CGPoint p[4];
    memcpy(p, s->p, sizeof p);
    for (int k = 1; k < 4; k++)   /* keep 0...t1 */
        for (int i = 3; i >= k; i--) p[i] = toward(p[i - 1], p[i], t1);
    double t = t1 > 0 ? t0 / t1 : 0;
    for (int k = 1; k < 4; k++)   /* of that, t...1 */
        for (int i = 0; i < 4 - k; i++) p[i] = toward(p[i], p[i + 1], t);
    memcpy(out, p, sizeof p);
}

/* How far along a segment's parameter a length is. */
static double
parameter_at(const Segment *s, double wanted)
{
    double gone = 0;
    CGPoint last = s->p[0];
    for (int k = 1; k <= 64; k++) {
        CGPoint q = on_segment(s, k / 64.0);
        double step = hypot(q.x - last.x, q.y - last.y);
        if (gone + step >= wanted) return (k - 1 + (step > 0 ? (wanted - gone) / step : 0)) / 64;
        gone += step, last = q;
    }
    return 1;
}

CGPathRef
FinchPathPart(CGPathRef path, double from, double to)
{
    Segments all = {0};
    CGPathApply(path, &all, add_element);
    double total = 0, gone = 0;
    for (size_t i = 0; i < all.n; i++) total += all.s[i].length;
    from = MAX(0, from) * total, to = MIN(1, to) * total;
    CGMutablePathRef out = CGPathCreateMutable();
    CGPoint pen = CGPointZero;
    BOOL drawing = NO;
    for (size_t i = 0; i < all.n; i++) {
        const Segment *s = &all.s[i];
        double a = MAX(from - gone, 0), b = MIN(to - gone, s->length);
        gone += s->length;
        if (b <= a) continue;
        CGPoint p[4];
        cut(s, a > 0 ? parameter_at(s, a) : 0, b < s->length ? parameter_at(s, b) : 1, p);
        if (!drawing || !CGPointEqualToPoint(pen, s->p[0])) CGPathMoveToPoint(out, NULL, p[0].x, p[0].y);
        CGPathAddCurveToPoint(out, NULL, p[1].x, p[1].y, p[2].x, p[2].y, p[3].x, p[3].y);
        drawing = YES;
        pen = s->p[3];
    }
    free(all.s);
    return out;
}

/* Which of n intervals x falls in, and how far into it. */
static size_t
interval(CAKeyframeAnimation *a, const double *paced, size_t n, double x, double *into)
{
    NSArray<NSNumber *> *times = [a keyTimes];
    double from = 0, to = 1;
    size_t i = 0;
    BOOL given = [times count] > n;
    for (i = 0; i < n; i++) {
        from = paced ? paced[i] : given ? [times[i] doubleValue] : (double)i / n;
        to = paced ? paced[i + 1] : given ? [times[i + 1] doubleValue] : (double)(i + 1) / n;
        if (x < to || i + 1 == n) break;
    }
    double t = to > from ? MAX(0, MIN(1, (x - from) / (to - from))) : 1;
    NSArray<CAMediaTimingFunction *> *f = [a timingFunctions];
    *into = i < [f count] ? eased(f[i], t) : t;
    return i;
}

static double
time_at(CAKeyframeAnimation *a, const double *paced, size_t n, size_t i)
{
    return paced ? paced[i] : [[a keyTimes] count] > n ? [[a keyTimes][i] doubleValue] : (double)i / n;
}

static double
number_at(NSArray<NSNumber *> *a, size_t i)
{
    return i < [a count] ? [a[i] doubleValue] : 0;
}

/* A key value's tangent, scaled for the interval after (out) or before it: Kochanek and
   Bartels' splines, over key times that needn't be even. */
static id
tangent(CAKeyframeAnimation *a, const double *paced, size_t n, size_t i, BOOL out)
{
    NSArray *v = [a values];
    if (i == 0) return plus(v[1], v[0], -1);
    if (i == n) return plus(v[n], v[n - 1], -1);
    double t = number_at([a tensionValues], i), c = number_at([a continuityValues], i), b = number_at([a biasValues], i);
    double before = time_at(a, paced, n, i) - time_at(a, paced, n, i - 1), after = time_at(a, paced, n, i + 1) - time_at(a, paced, n, i);
    double k = before + after > 0 ? 2 * (out ? after : before) / (before + after) : 1;
    double p = (1 - t) * (1 + b) * (out ? 1 + c : 1 - c) / 2, q = (1 - t) * (1 - b) * (out ? 1 - c : 1 + c) / 2;
    id zero = plus(v[i], v[i], -1);
    return plus(plus(zero, plus(v[i], v[i - 1], -1), p * k), plus(v[i + 1], v[i], -1), q * k);
}

static id
keyframe(CAKeyframeAnimation *a, double x, double *angle)
{
    NSString *mode = [a calculationMode];
    BOOL discrete = [mode isEqualToString:kCAAnimationDiscrete];
    BOOL pace = [mode isEqualToString:kCAAnimationPaced] || [mode isEqualToString:kCAAnimationCubicPaced];
    BOOL cubic = [mode isEqualToString:kCAAnimationCubic] || [mode isEqualToString:kCAAnimationCubicPaced];
    id out = nil;
    double into;
    if ([a path]) {
        Segments all = {0};
        CGPathApply([a path], &all, add_element);
        if (!all.n) {
            free(all.s);
            return [NSValue valueWithPoint:NSPointFromCGPoint(all.now)];
        }
        double *paced = NULL, total = 0;
        if (pace) {
            paced = calloc(all.n + 1, sizeof *paced);
            for (size_t i = 0; i < all.n; i++) total += all.s[i].length, paced[i + 1] = total;
            for (size_t i = 0; i <= all.n && total > 0; i++) paced[i] /= total;
        }
        size_t i = interval(a, paced, all.n, x, &into);
        const Segment *s = &all.s[i];
        if (discrete) into = 0;
        if (pace && s->length > 0) into = parameter_at(s, into * s->length);   /* (the point that far along the curve) */
        CGPoint p = on_segment(s, into);
        CGPoint near = on_segment(s, MAX(0, into - 0.001)), next = on_segment(s, MIN(1, into + 0.001));
        *angle = atan2(next.y - near.y, next.x - near.x);
        out = [NSValue valueWithPoint:NSPointFromCGPoint(p)];
        free(paced), free(all.s);
        return out;
    }
    NSArray *v = [a values];
    size_t count = [v count];
    if (!count) return nil;
    if (count == 1) return v[0];
    if (discrete) return v[MIN(interval(a, NULL, count, x, &into), count - 1)];
    size_t n = count - 1;
    double *paced = NULL;
    if (pace) {
        double total = 0;
        paced = calloc(count, sizeof *paced);
        for (size_t i = 0; i < n; i++) total += distance(v[i], v[i + 1]), paced[i + 1] = total;
        for (size_t i = 0; i < count && total > 0; i++) paced[i] /= total;
    }
    size_t i = interval(a, paced, n, x, &into);
    double d[16];
    if (cubic && n > 1 && ([v[i] isKindOfClass:[NSNumber class]] || (doubles_in(v[i], d, 16) && !is_transform(v[i])))) {
        double t = into, t2 = t * t, t3 = t2 * t;
        id zero = plus(v[i], v[i], -1);
        out = plus(plus(zero, v[i], 2 * t3 - 3 * t2 + 1), v[i + 1], 3 * t2 - 2 * t3);
        out = plus(out, tangent(a, paced, n, i, YES), t3 - 2 * t2 + t);
        out = plus(out, tangent(a, paced, n, i + 1, NO), t3 - t2);
    } else {
        out = mix(v[i], v[i + 1], into);
    }
    free(paced);
    return out;
}

#pragma mark Applying

static id
through_function(CAValueFunction *f, id v)
{
    NSString *name = [f name];
    double x = 0, y = 0, z = 0;
    if ([v isKindOfClass:[NSArray class]]) {
        if ([v count] < 3) return nil;
        x = [v[0] doubleValue], y = [v[1] doubleValue], z = [v[2] doubleValue];
    } else {
        x = y = z = [v doubleValue];
    }
    CATransform3D m = CATransform3DIdentity;
    if ([name isEqualToString:kCAValueFunctionRotateX]) m = CATransform3DMakeRotation(x, 1, 0, 0);
    else if ([name isEqualToString:kCAValueFunctionRotateY]) m = CATransform3DMakeRotation(x, 0, 1, 0);
    else if ([name isEqualToString:kCAValueFunctionRotateZ]) m = CATransform3DMakeRotation(x, 0, 0, 1);
    else if ([name isEqualToString:kCAValueFunctionScale]) m = CATransform3DMakeScale(x, y, z);
    else if ([name isEqualToString:kCAValueFunctionScaleX]) m = CATransform3DMakeScale(x, 1, 1);
    else if ([name isEqualToString:kCAValueFunctionScaleY]) m = CATransform3DMakeScale(1, x, 1);
    else if ([name isEqualToString:kCAValueFunctionScaleZ]) m = CATransform3DMakeScale(1, 1, x);
    else if ([name isEqualToString:kCAValueFunctionTranslate]) m = CATransform3DMakeTranslation(x, y, z);
    else if ([name isEqualToString:kCAValueFunctionTranslateX]) m = CATransform3DMakeTranslation(x, 0, 0);
    else if ([name isEqualToString:kCAValueFunctionTranslateY]) m = CATransform3DMakeTranslation(0, x, 0);
    else if ([name isEqualToString:kCAValueFunctionTranslateZ]) m = CATransform3DMakeTranslation(0, 0, x);
    return [NSValue valueWithCATransform3D:m];
}

id
FinchValueSum(id a, id b) { return plus(a, b, 1); }

void
FinchAnimationApply(CAAnimation *a, CFTimeInterval time, CALayer *layer)
{
    double into, cycles;
    if (!place(a, time, &into, &cycles)) return;
    double duration = length_of(a), x = eased([a timingFunction], into / duration);
    if ([a isKindOfClass:[CAAnimationGroup class]]) {
        for (CAAnimation *each in [(CAAnimationGroup *)a animations]) FinchAnimationApply(each, x * duration, layer);
        return;
    }
    if ([a isKindOfClass:[CATransition class]]) {
        double start = [(CATransition *)a startProgress], end = [(CATransition *)a endProgress];
        [layer _finchTransition:(CATransition *)a amount:start + (end - start) * x];
        return;
    }
    if (![a isKindOfClass:[CAPropertyAnimation class]]) return;
    CAPropertyAnimation *p = (CAPropertyAnimation *)a;
    NSString *path = [p keyPath];
    if (![path length]) return;
    id now = [layer valueForKeyPath:path], value = nil, first = nil, last = nil;
    double angle = 0;
    if ([p isKindOfClass:[CABasicAnimation class]]) {
        CABasicAnimation *b = (CABasicAnimation *)p;
        id from = [b fromValue], to = [b toValue], by = [b byValue];
        first = from ?: to && by ? plus(to, by, -1) : now;
        last = to ?: by ? plus(first, by, 1) : now;
        if ([p isKindOfClass:[CASpringAnimation class]]) x = spring((CASpringAnimation *)p, into);
        if ([path isEqualToString:@"contents"] && first != last) {
            [layer _finchCrossfadeFrom:first amount:x];
            if (to) [layer setValue:to forKeyPath:path];
            return;
        }
        /* (what isn't given is the layer's value, which has to be of the same kind) */
        if (!first && [last isKindOfClass:[NSNumber class]]) first = @0;
        value = mix(first, last, x);
    } else if ([p isKindOfClass:[CAKeyframeAnimation class]]) {
        CAKeyframeAnimation *k = (CAKeyframeAnimation *)p;
        value = keyframe(k, x, &angle);
        first = [[k values] firstObject], last = [[k values] lastObject];
    }
    if (!value) return;
    if ([p isCumulative] && cycles > 0 && first && last) value = plus(value, plus(last, first, -1), cycles);
    if ([p valueFunction]) value = through_function([p valueFunction], value);
    if ([p isAdditive] && now) value = plus(now, value, 1);
    if (value) [layer setValue:value forKeyPath:path];
    if ([p isKindOfClass:[CAKeyframeAnimation class]] && [(CAKeyframeAnimation *)p path] && [(CAKeyframeAnimation *)p rotationMode]) {
        if ([[(CAKeyframeAnimation *)p rotationMode] isEqualToString:kCAAnimationRotateAutoReverse]) angle += M_PI;
        [layer setTransform:CATransform3DConcat(CATransform3DMakeRotation(angle, 0, 0, 1), [layer transform])];
    }
}

/* For AppKit's animators: what an animation makes of any value on the way from `from` to `to`,
   so long after it began, and whether it is over by then. */
__attribute__((visibility("default"))) id
FinchAnimationValue(CAAnimation *animation, CFTimeInterval elapsed, id from, id to, BOOL *over)
{
    CAAnimation *a = [[animation copy] autorelease];
    [a setBeginTime:0];
    *over = elapsed * fabs([a speed]) >= FinchAnimationTotal(a);
    if (![a isKindOfClass:[CAPropertyAnimation class]]) return to;
    [(CAPropertyAnimation *)a setKeyPath:@"finchValue"];
    if ([a isKindOfClass:[CABasicAnimation class]] && ![(CABasicAnimation *)a fromValue] && ![(CABasicAnimation *)a byValue])
        [(CABasicAnimation *)a setFromValue:from];
    CALayer *scratch = [CALayer layer];
    [scratch setValue:to forKey:@"finchValue"];
    FinchAnimationApply(a, elapsed, scratch);
    return [scratch valueForKey:@"finchValue"];
}
