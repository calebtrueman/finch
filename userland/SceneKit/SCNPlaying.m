/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* SceneKit: how animations play. A frame's values are worked out here and written into copies of the objects. */
#import "SCN_Finch.h"
#import <objc/runtime.h>

#pragma mark - Values

typedef enum { FSCNNothing, FSCNNumbers, FSCNTurn, FSCNMatrix, FSCNColorValue, FSCNObject } FSCNValueKind;
typedef struct {
    FSCNValueKind kind;
    int count;
    double v[16];
    id object;
} FSCNValue;
static const FSCNValue kNothing = { .kind = FSCNNothing };

static double Linear(double s) { return copysign(fabs(s) <= 0.04045 ? fabs(s) / 12.92 : pow((fabs(s) + 0.055) / 1.055, 2.4), s); }
static double Encoded(double l) { return copysign(fabs(l) <= 0.0031308 ? fabs(l) * 12.92 : 1.055 * pow(fabs(l), 1 / 2.4) - 0.055, l); }

/* The number of doubles that a struct is made of; 0 if it has anything else in it. */
static int Doubles(const char *type)
{
    const char *p = strchr(type, '=');
    int count = 0;
    if (type[0] != '{' || !p) return 0;
    for (p++; *p; p++) {
        if (*p == 'd') count++;
        else if (*p == '{') {
            const char *inner = strchr(p, '=');
            if (!inner) return 0;
            p = inner;
        } else if (*p != '}') return 0;
    }
    return count <= 16 ? count : 0;
}
static FSCNValue ValueOf(id from, BOOL turn)
{
    FSCNValue out = kNothing;
    if (!from) return out;
    if (CFGetTypeID((__bridge CFTypeRef)from) == CGColorGetTypeID() || [from isKindOfClass:NSColor.class]) {
        simd_float4 c = FSCNColorSRGB(from);
        out.kind = FSCNColorValue;
        out.count = 4;
        for (int i = 0; i < 4; i++) out.v[i] = i < 3 ? Linear(c[i]) : c[i];
        return out;
    }
    if ([from isKindOfClass:NSNumber.class]) {
        out.kind = FSCNNumbers;
        out.count = 1;
        out.v[0] = [from doubleValue];
        return out;
    }
    int count = [from isKindOfClass:NSValue.class] ? Doubles([from objCType]) : 0;
    if (!count) {
        out.kind = FSCNObject;
        out.object = from;
        return out;
    }
    out.kind = count == 16 ? FSCNMatrix : turn && count == 4 ? FSCNTurn : FSCNNumbers;
    out.count = count;
    [from getValue:out.v size:(NSUInteger)count * sizeof(double)];
    return out;
}
/* As the kind of thing that `like` is. */
static id Boxed(const FSCNValue *from, id like)
{
    switch (from->kind) {
    case FSCNNothing: return nil;
    case FSCNObject: return from->object;
    case FSCNColorValue: return FSCNExtendedSRGBA(simd_make_float4((float)Encoded(from->v[0]), (float)Encoded(from->v[1]), (float)Encoded(from->v[2]), (float)from->v[3]));
    default: break;
    }
    if (from->count == 1) {
        if (CFGetTypeID((__bridge CFTypeRef)(like ?: @0)) == CFBooleanGetTypeID()) return @((BOOL)((long)from->v[0] != 0));
        return @(from->v[0]);
    }
    const char *type = [like isKindOfClass:NSValue.class] && Doubles([like objCType]) == from->count ? [like objCType]
                     : from->count == 16 ? @encode(SCNMatrix4) : from->count == 4 ? @encode(SCNVector4) : from->count == 3 ? @encode(SCNVector3) : @encode(NSPoint);
    return [NSValue valueWithBytes:from->v objCType:type];
}

static simd_float4x4 MatrixOf(const FSCNValue *v)
{
    simd_float4x4 m;
    for (int i = 0; i < 16; i++) ((float *)&m)[i] = (float)v->v[i];
    return m;
}
static FSCNValue FromMatrix(simd_float4x4 m)
{
    FSCNValue out = { .kind = FSCNMatrix, .count = 16 };
    for (int i = 0; i < 16; i++) out.v[i] = ((const float *)&m)[i];
    return out;
}
static simd_quatf QuatOf(const FSCNValue *v) { return simd_quaternion((float)v->v[0], (float)v->v[1], (float)v->v[2], (float)v->v[3]); }
static BOOL Alike(const FSCNValue *a, const FSCNValue *b) { return a->kind == b->kind && a->count == b->count; }

static FSCNValue Mix(FSCNValue a, FSCNValue b, double x)
{
    if (b.kind == FSCNNumbers && a.kind == FSCNNothing) {       /* a value that wasn't there counts from 0 */
        a = b;
        memset(a.v, 0, sizeof a.v);
    }
    if (!Alike(&a, &b)) return x < 1 && a.kind != FSCNNothing ? a : b;
    switch (a.kind) {
    case FSCNNothing: break;
    case FSCNObject: return x < 1 ? a : b;
    case FSCNNumbers: case FSCNColorValue:
        for (int i = 0; i < a.count; i++) a.v[i] += (b.v[i] - a.v[i]) * x;
        break;
    case FSCNTurn: {
        simd_float4 q = simd_slerp(QuatOf(&a), QuatOf(&b), (float)x).vector;
        for (int i = 0; i < 4; i++) a.v[i] = q[i];
        break;
    }
    case FSCNMatrix: {
        if (x <= 0) return a;
        if (x == 1) return b;
        FSCNTransform from = FSCNTransformIdentity, to = FSCNTransformIdentity;
        FSCNTransformSetMatrix(&from, MatrixOf(&a));
        FSCNTransformSetMatrix(&to, MatrixOf(&b));
        from.position += (to.position - from.position) * (float)x;
        from.scale += (to.scale - from.scale) * (float)x;
        from.rotation = simd_slerp(simd_quaternion(FSCNTransformQuaternion(&from)), simd_quaternion(FSCNTransformQuaternion(&to)), (float)x).vector;
        from.kind = FSCNQuaternion;
        from.hasMatrix = NO;
        return FromMatrix(FSCNTransformMatrix(&from));
    }
    }
    return a;
}
/* a, and k times b on top */
static FSCNValue Plus(FSCNValue a, FSCNValue b, double k)
{
    if (!Alike(&a, &b) || k == 0) return a;
    if (a.kind == FSCNNumbers || a.kind == FSCNColorValue) for (int i = 0; i < a.count; i++) a.v[i] += k * b.v[i];
    for (long i = 0; i < MIN((long)k, 1000); i++) {
        if (a.kind == FSCNMatrix) a = FromMatrix(simd_mul(MatrixOf(&a), MatrixOf(&b)));
        else if (a.kind == FSCNTurn) {
            simd_float4 q = simd_mul(QuatOf(&a), QuatOf(&b)).vector;
            for (int j = 0; j < 4; j++) a.v[j] = q[j];
        } else break;
    }
    return a;
}
static BOOL Same(const FSCNValue *a, const FSCNValue *b)
{
    return Alike(a, b) && a->object == b->object && !memcmp(a->v, b->v, sizeof(double) * (size_t)a->count);
}

#pragma mark - What an animation moves

/* A part of a value: a matrix's translation, a vector's y. NO if it hasn't got one. */
static BOOL Part(const FSCNValue *whole, NSString *name, FSCNValue *part)
{
    if (whole->kind == FSCNMatrix) {
        FSCNTransform t = FSCNTransformIdentity;
        FSCNTransformSetMatrix(&t, MatrixOf(whole));
        simd_float4 v;
        BOOL turn = [name isEqualToString:@"quaternion"];
        if ([name isEqualToString:@"translation"]) v = simd_make_float4(t.position, 0);
        else if ([name isEqualToString:@"scale"]) v = simd_make_float4(t.scale, 0);
        else if ([name isEqualToString:@"rotation"]) v = FSCNTransformAxisAngle(&t);
        else if (turn) v = FSCNTransformQuaternion(&t);
        else return NO;
        *part = (FSCNValue){ .kind = turn ? FSCNTurn : FSCNNumbers, .count = turn || [name isEqualToString:@"rotation"] ? 4 : 3, .v = { v.x, v.y, v.z, v.w } };
        return YES;
    }
    if (whole->kind != FSCNNumbers && whole->kind != FSCNTurn) return NO;
    if (name.length != 1) return NO;
    NSUInteger at = [@"xyzw" rangeOfString:name].location;
    if (at == NSNotFound || (int)at >= whole->count || whole->count < 2) return NO;
    *part = (FSCNValue){ .kind = FSCNNumbers, .count = 1, .v = { whole->v[at] } };
    return YES;
}
static void SetPart(FSCNValue *whole, NSString *name, const FSCNValue *part)
{
    if (whole->kind != FSCNMatrix) {
        whole->v[[@"xyzw" rangeOfString:name].location] = part->v[0];
        return;
    }
    FSCNTransform t = FSCNTransformIdentity;
    FSCNTransformSetMatrix(&t, MatrixOf(whole));
    simd_float4 v = simd_make_float4((float)part->v[0], (float)part->v[1], (float)part->v[2], (float)part->v[3]);
    if ([name isEqualToString:@"translation"]) t.position = v.xyz;
    else if ([name isEqualToString:@"scale"]) t.scale = v.xyz;
    else {
        t.rotation = v;
        t.kind = [name isEqualToString:@"rotation"] ? FSCNAxisAngle : FSCNQuaternion;
    }
    t.hasMatrix = NO;
    *whole = FromMatrix(FSCNTransformMatrix(&t));
}

/* From an object along a key path to the object that has the property, the property, and the part of it. */
static BOOL Resolve(id<FSCNAnimated> from, NSArray<NSString *> *path, id<FSCNAnimated> __strong *object, NSString *__strong *key, NSArray<NSString *> *__strong *parts)
{
    id at = from;
    NSUInteger i = 0;
    for (; at && i + 1 < path.count; i++) {
        NSString *name = path[i];
        if ([at isKindOfClass:SCNNode.class]) {
            if ([name hasPrefix:@"/"]) {        /* a node by its name, or this one; the name may have dots */
                SCNNode *top = at;
                NSString *full = [name substringFromIndex:1];
                NSUInteger last = i;
                for (at = [top _finchNodeNamed:full]; !at && last + 2 < path.count; at = [top _finchNodeNamed:full]) full = [full stringByAppendingFormat:@".%@", path[++last]];
                if (at) i = last;
            }
            else if ([@[ @"light", @"camera", @"geometry", @"morpher" ] containsObject:name]) at = [at valueForKey:name];
            else if ([name isEqualToString:@"transform"]) {
                NSString *part = @{ @"translation": @"position", @"scale": @"scale", @"rotation": @"rotation", @"quaternion": @"orientation" }[path[i + 1]];
                if (!part) return NO;
                *object = at;
                *key = part;
                *parts = [path subarrayWithRange:NSMakeRange(i + 2, path.count - i - 2)];
                return YES;
            } else break;
        } else if ([at isKindOfClass:SCNMorpher.class]) {       /* a target's name may have a dot in it */
            path = @[ [[path subarrayWithRange:NSMakeRange(i, path.count - i)] componentsJoinedByString:@"."] ];
            i = 0;
            break;
        } else if ([at isKindOfClass:SCNGeometry.class] && [name hasPrefix:@"materials["]) {
            NSArray *materials = [(SCNGeometry *)at materials];
            NSInteger index = [name substringFromIndex:10].integerValue;
            at = index >= 0 && (NSUInteger)index < materials.count ? materials[(NSUInteger)index] : nil;
        } else {
            id next = nil;
            @try { next = [at valueForKey:name]; } @catch (NSException *e) { return NO; }
            if (![next isKindOfClass:SCNMaterial.class] && ![next isKindOfClass:SCNMaterialProperty.class]) break;
            at = next;
        }
    }
    if (!at || i >= path.count) return NO;
    *object = at;
    *key = path[i];
    if ([at isKindOfClass:SCNNode.class]) *key = @{ @"translation": @"position", @"quaternion": @"orientation" }[path[i]] ?: path[i];
    *parts = [path subarrayWithRange:NSMakeRange(i + 1, path.count - i - 1)];
    return YES;
}

/* An object's value being read and written part by part. */
typedef struct {
    id object, now;
    NSString *key;
    NSArray<NSString *> *parts;
    FSCNValue whole, middle, value;     /* the property, a part of it, and what is asked for */
} FSCNPlace;
static BOOL Turns(NSString *key) { return [@[ @"orientation", @"worldOrientation" ] containsObject:key]; }
static BOOL Open(FSCNPlace *p)
{
    @try { p->now = [p->object valueForKey:p->key]; } @catch (NSException *e) { return NO; }
    p->whole = p->value = ValueOf(p->now, Turns(p->key));
    if (p->parts.count > 2) return NO;
    if (p->parts.count > 0 && !Part(&p->whole, p->parts[0], &p->value)) return NO;
    p->middle = p->value;
    if (p->parts.count > 1 && !Part(&p->middle, p->parts[1], &p->value)) return NO;
    return YES;
}
static void Write(FSCNPlace *p)
{
    if (p->parts.count > 1) {
        SetPart(&p->middle, p->parts[1], &p->value);
        p->value = p->middle;
    }
    if (p->parts.count > 0) {
        SetPart(&p->whole, p->parts[0], &p->value);
        p->value = p->whole;
    }
    id value = Boxed(&p->value, p->now);
    @try { if (value) [p->object setValue:value forKey:p->key]; } @catch (NSException *e) {}
}

FSCNPropertyKind FSCNKindOfProperty(id<FSCNAnimated> object, NSString *path)
{
    FSCNPlace p = { .object = nil };
    id<FSCNAnimated> at = nil;
    NSString *key = nil;
    NSArray<NSString *> *parts = nil;
    if (!path || !Resolve(object, [path componentsSeparatedByString:@"."], &at, &key, &parts)) return FSCNUnknownKind;
    p.object = at;
    p.key = key;
    p.parts = parts;
    if (!Open(&p) || p.value.kind == FSCNNothing) return FSCNUnknownKind;
    if (parts.count) return FSCNPartKind;
    if (![p.now isKindOfClass:NSValue.class]) return FSCNOtherKind;
    const char *type = [p.now objCType];
    if (!strcmp(type, @encode(SCNVector3))) return FSCNThreeKind;
    if (![p.now isKindOfClass:NSNumber.class]) return FSCNOtherKind;
    return CFGetTypeID((__bridge CFTypeRef)p.now) == CFBooleanGetTypeID() ? FSCNBoolKind : *type == 'd' || *type == 'f' ? FSCNFloatKind : FSCNOtherKind;
}

#pragma mark - An animation, ready to play

@interface FSCNClip : NSObject {
@public
    double duration, repeats, begin, offset, speed, fadeIn, fadeOut;
    BOOL reverses, fillsForward, fillsBackward, additive, cumulative, eased;
    float curve[4];
    NSArray<NSString *> *path;
    NSArray<FSCNClip *> *children;          /* a group's */
    CAAnimation *source;                    /* the values */
    NSArray *values;                        /* a keyframe animation's */
    NSMutableData *times;                   /* double: when each of them is reached */
    BOOL discrete, cubic;
}
@end
@implementation FSCNClip
@end

static void SetCurve(FSCNClip *c, CAMediaTimingFunction *f)
{
    if (!(c->eased = f != nil)) return;
    [f getControlPointAtIndex:1 values:c->curve];
    [f getControlPointAtIndex:2 values:c->curve + 2];
}
/* Where a curve is at x. Newton's way, and as near as macOS goes; where that fails, by halving, which always ends. */
static double Ease(const float *c, double x)
{
    if (x <= 0 || x >= 1) return MIN(MAX(x, 0), 1);
    double t = x;
    BOOL found = NO;
    for (int i = 0; i < 8 && !found; i++) {
        double u = 1 - t, off = 3 * u * u * t * c[0] + 3 * u * t * t * c[2] + t * t * t - x;
        if ((found = fabs(off) < 0.001)) break;
        double slope = 3 * u * u * c[0] + 6 * u * t * (c[2] - c[0]) + 3 * t * t * (1 - c[2]);
        if (fabs(slope) < 1e-6) break;
        t -= off / slope;
    }
    if (!found || t < 0 || t > 1) {
        double low = 0, high = 1;
        t = x;
        for (int i = 0; i < 50; i++) {
            double u = 1 - t, at = 3 * u * u * t * c[0] + 3 * u * t * t * c[2] + t * t * t;
            if (at < x) low = t; else high = t;
            t = (low + high) / 2;
        }
    }
    double u = 1 - t;
    return 3 * u * u * t * c[1] + 3 * u * t * t * c[3] + t * t * t;
}
static double Distance(const FSCNValue *a, const FSCNValue *b)
{
    double sum = 0;
    if (Alike(a, b)) for (int i = 0; i < a->count; i++) sum += (a->v[i] - b->v[i]) * (a->v[i] - b->v[i]);
    return sqrt(sum);
}
/* When each key frame is: by the app's times (stretched so that the last one is the end), by the distance, or evenly. */
static void SetFrames(FSCNClip *c, CAKeyframeAnimation *k)
{
    NSArray<NSNumber *> *given = k.keyTimes;
    NSString *mode = k.calculationMode;
    BOOL paced = [mode isEqual:kCAAnimationPaced] || [mode isEqual:kCAAnimationCubicPaced];
    c->discrete = [mode isEqual:kCAAnimationDiscrete];
    c->cubic = [mode isEqual:kCAAnimationCubic] || [mode isEqual:kCAAnimationCubicPaced];
    c->values = k.values;
    if (paced) given = nil;
    NSUInteger n = given.count ? MIN(given.count, c->values.count) : c->values.count;
    c->times = [NSMutableData dataWithLength:n * sizeof(double)];
    double *t = c->times.mutableBytes;
    if (n < 2) return;
    for (NSUInteger i = 0; i < n; i++) t[i] = given.count ? given[i].doubleValue : (double)i;
    if (paced) {
        FSCNValue last = ValueOf(c->values[0], NO);
        for (NSUInteger i = 1; i < n; i++) {
            FSCNValue next = ValueOf(c->values[i], NO);
            t[i] = t[i - 1] + Distance(&last, &next);
            last = next;
        }
        if (!(t[n - 1] > 0)) for (NSUInteger i = 0; i < n; i++) t[i] = (double)i;
    }
    double end = t[n - 1];
    if (end > 0) for (NSUInteger i = 0; i < n; i++) t[i] /= end;
}
static FSCNClip *Clip(CAAnimation *a)
{
    FSCNClip *c = [FSCNClip new];
    c->source = a;
    c->duration = a.duration > 0 ? a.duration : 0.25;
    c->reverses = a.autoreverses;
    c->repeats = a.repeatCount > 0 ? a.repeatCount : a.repeatDuration > 0 ? a.repeatDuration / (c->duration * (c->reverses ? 2 : 1)) : 1;
    c->begin = a.beginTime;
    c->offset = a.timeOffset;
    c->speed = a.speed;
    c->fadeIn = a.fadeInDuration;
    c->fadeOut = a.fadeOutDuration;
    c->fillsForward = [a.fillMode isEqual:kCAFillModeForwards] || [a.fillMode isEqual:kCAFillModeBoth];
    c->fillsBackward = [a.fillMode isEqual:kCAFillModeBackwards] || [a.fillMode isEqual:kCAFillModeBoth];
    SetCurve(c, a.timingFunction);
    if ([a isKindOfClass:CAPropertyAnimation.class]) {
        CAPropertyAnimation *p = (CAPropertyAnimation *)a;
        c->path = [p.keyPath componentsSeparatedByString:@"."] ?: @[];
        c->additive = p.additive;
        c->cumulative = p.cumulative;
        if ([a isKindOfClass:CAKeyframeAnimation.class]) SetFrames(c, (CAKeyframeAnimation *)a);
    } else if ([a isKindOfClass:CAAnimationGroup.class]) {
        NSMutableArray *children = [NSMutableArray new];
        for (CAAnimation *each in ((CAAnimationGroup *)a).animations) [children addObject:Clip(each)];
        c->children = children;
    }
    return c;
}
static double Total(const FSCNClip *c) { return c->duration * c->repeats * (c->reverses ? 2 : 1); }

#pragma mark - Its value at a time

static double Spring(CASpringAnimation *a, double t)
{
    double mass = a.mass > 0 ? a.mass : 1, w0 = sqrt(MAX(a.stiffness, 0) / mass), decay = a.damping / (2 * mass), v0 = -a.initialVelocity;
    if (!(w0 > 0)) return 1;
    if (decay < w0) {
        double w = sqrt(w0 * w0 - decay * decay);
        return 1 - exp(-decay * t) * (cos(w * t) + (v0 + decay) / w * sin(w * t));
    }
    if (decay == w0) return 1 - exp(-w0 * t) * (1 + (v0 + w0) * t);
    double w = sqrt(decay * decay - w0 * w0);
    return 1 - (exp((w - decay) * t) * (1 + (v0 + decay) / w) + exp((-w - decay) * t) * (1 - (v0 + decay) / w)) / 2;
}
static double Setting(NSArray<NSNumber *> *a, NSUInteger i) { return i < a.count ? a[i].doubleValue : 0; }
/* How the curve leaves a key frame, or arrives at it (Kochanek and Bartels), for a segment `length` long. */
static double Tangent(CAKeyframeAnimation *k, const double *t, NSUInteger n, NSUInteger i, double before, double at, double after, BOOL arrives, double length)
{
    double tension = Setting(k.tensionValues, i), continuity = Setting(k.continuityValues, i), bias = Setting(k.biasValues, i);
    if (arrives) continuity = -continuity;
    double m = (1 - tension) * ((1 + bias) * (1 + continuity) * (at - before) + (1 - bias) * (1 - continuity) * (after - at)) / 2;
    if (i == 0 || i + 1 == n) return m;
    double around = t[i + 1] - t[i - 1];
    return around > 0 ? m * 2 * length / around : m;
}
static FSCNValue Frame(const FSCNClip *c, double x, BOOL turn)
{
    CAKeyframeAnimation *k = (CAKeyframeAnimation *)c->source;
    const double *t = c->times.bytes;
    NSUInteger n = c->times.length / sizeof(double), i = 0;
    if (!n) return kNothing;
    if (n == 1) return ValueOf(c->values[0], turn);
    while (i + 2 < n && t[i + 1] < x) i++;
    FSCNValue a = ValueOf(c->values[i], turn), b = ValueOf(c->values[i + 1], turn);
    if (c->discrete) return a;
    double length = t[i + 1] - t[i], s = length > 0 ? MIN(MAX((x - t[i]) / length, 0), 1) : x < t[i] ? 0 : 1;
    if (i < k.timingFunctions.count) {
        float curve[4];
        [k.timingFunctions[i] getControlPointAtIndex:1 values:curve];
        [k.timingFunctions[i] getControlPointAtIndex:2 values:curve + 2];
        s = Ease(curve, s);
    }
    if (!c->cubic || !Alike(&a, &b) || a.kind != FSCNNumbers) return Mix(a, b, s);
    FSCNValue before = i ? ValueOf(c->values[i - 1], turn) : kNothing, after = i + 2 < n ? ValueOf(c->values[i + 2], turn) : kNothing, out = a;
    double s2 = s * s, s3 = s2 * s;
    for (int j = 0; j < a.count; j++) {
        /* past the ends it goes on straight */
        double p0 = Alike(&before, &a) ? before.v[j] : 2 * a.v[j] - b.v[j], p3 = Alike(&after, &a) ? after.v[j] : 2 * b.v[j] - a.v[j];
        double leave = Tangent(k, t, n, i, p0, a.v[j], b.v[j], NO, length), arrive = Tangent(k, t, n, i + 1, a.v[j], b.v[j], p3, YES, length);
        out.v[j] = (2 * s3 - 3 * s2 + 1) * a.v[j] + (s3 - 2 * s2 + s) * leave + (3 * s2 - 2 * s3) * b.v[j] + (s3 - s2) * arrive;
    }
    return out;
}
/* A number for a vector stands for each of its parts, and the value of an SCNVector3 has a fourth one, as on macOS. */
static FSCNValue Fitting(FSCNValue v, const FSCNValue *like)
{
    if (v.kind == FSCNNumbers && v.count == 4 && like->kind == FSCNNumbers && like->count == 3) v.count = 3;
    if (v.kind != FSCNNumbers || v.count != 1 || like->kind != FSCNNumbers || like->count < 2) return v;
    v.count = like->count;
    for (int i = 1; i < v.count; i++) v.v[i] = v.v[0];
    return v;
}
static FSCNValue Value(const FSCNClip *c, double x, double seconds, const FSCNValue *now, BOOL turn)
{
    if (c->values) return Fitting(Frame(c, x, turn), now);
    if (![c->source isKindOfClass:CABasicAnimation.class]) return kNothing;
    CABasicAnimation *b = (CABasicAnimation *)c->source;
    FSCNValue from = Fitting(ValueOf(b.fromValue, turn), now), to = Fitting(ValueOf(b.toValue, turn), now), by = Fitting(ValueOf(b.byValue, turn), now);
    if (from.kind && !to.kind) to = by.kind ? Plus(from, by, 1) : *now;
    else if (!from.kind && to.kind) from = by.kind ? Plus(to, by, -1) : *now;
    else if (!from.kind) {
        if (!by.kind) return kNothing;
        from = *now;
        to = Plus(from, by, 1);
    }
    if ([b isKindOfClass:CASpringAnimation.class]) x = Spring((CASpringAnimation *)b, seconds);
    return Mix(from, to, x);
}

/* Where an animation is: how far, and in which round. NO if it doesn't show then. */
static BOOL Locate(const FSCNClip *c, double elapsed, double *x, long *cycle, double *weight)
{
    double total = Total(c), at = elapsed;
    if (at < 0) {
        if (!c->fillsBackward) return NO;
        at = 0;
    }
    BOOL past = at > total;
    if (past) {
        if (!c->fillsForward) return NO;
        at = total;
    }
    *weight = 1;
    if (c->fadeIn > 0 && at < c->fadeIn) *weight *= at / c->fadeIn;
    if (c->fadeOut > 0 && at > total - c->fadeOut) *weight *= MAX(0, (total - at) / c->fadeOut);
    at += c->offset;
    double rounds = floor(at / c->duration), local = at > c->duration ? at - rounds * c->duration : at;
    if (past && local <= 0 && rounds > 0) {     /* what stays is the end, not the next start */
        rounds--;
        local = c->duration;
    }
    *cycle = rounds < 1e9 ? (long)rounds : (long)1e9;
    BOOL back = c->reverses && fmod(rounds, 2) != 0;
    if (c->reverses) *cycle /= 2;
    if (c->speed < 0) back = !back;
    *x = MIN(MAX((back ? c->duration - local : local) / c->duration, 0), 1);
    return YES;
}
/*
 * Writes the animation's value, over what is there. NO if there's nothing at its key path: such an animation
 * never ends either, as on macOS.
 */
static BOOL Play(const FSCNClip *c, id<FSCNAnimated> owner, FSCNFrameUpdate *update, double elapsed, double weight)
{
    if (c->children) {
        BOOL found = !c->children.count;
        double x, own;
        long cycle;
        BOOL shows = !isnan(elapsed) && Locate(c, elapsed, &x, &cycle, &own) && x > 0;     /* a group's very first moment is nobody's */
        double inside = !shows ? 0 : (c->eased ? Ease(c->curve, x) : x) * c->duration;
        for (FSCNClip *each in c->children)
            found |= Play(each, owner, update, shows ? (inside - each->begin) * fabs(each->speed) : NAN, shows ? weight * own : 0);
        return found;
    }
    id<FSCNAnimated> object;
    NSString *key;
    NSArray *parts;
    if (!c->path || !Resolve(owner, c->path, &object, &key, &parts)) return NO;
    FSCNAnimations *a = [object _finchAnimations:NO];
    if (!a || a->update != update) return YES;      /* not in what is being shown */
    FSCNPlace place = { .object = a->shown ?: object, .key = key, .parts = parts };
    if (!Open(&place)) return NO;
    double x, own;
    long cycle;
    if (isnan(elapsed) || !Locate(c, elapsed, &x, &cycle, &own)) return YES;
    if (c->eased) x = Ease(c->curve, x);
    BOOL turn = place.value.kind == FSCNTurn;
    FSCNValue v = Value(c, x, x * c->duration, &place.value, turn);
    if (!v.kind) return YES;
    if (place.value.kind && !Alike(&v, &place.value) && place.value.kind != FSCNObject && v.kind != FSCNObject) return YES;
    if (c->cumulative && cycle > 0) v = Plus(v, Value(c, 1, c->duration, &place.value, turn), cycle);
    weight *= own;
    if (c->additive) place.value = Mix(place.value, Plus(place.value, v, 1), weight);
    else place.value = weight == 1 ? v : Mix(place.value, v, weight);
    if (!a->shown) place.object = a->shown = [object _finchShownCopy];
    Write(&place);
    return YES;
}

#pragma mark - What plays on an object

@interface FSCNPlaying : NSObject {
@public
    NSString *key;
    SCNAnimationPlayer *player;
    FSCNClip *clip;
    NSUInteger version;
    BOOL fades, told;           /* removed, and on its way out from the next frame on */
    double fadeDuration, faded;
    id waiter;                  /* the transaction that waits for its end */
    /* a transaction's change, which has no player */
    NSString *changed;
    FSCNValue from;
    double duration, start, begun;
    BOOL eased, committed;
    float curve[4];
    int depth;
    __weak id<FSCNAnimated> object;
}
@end
@implementation FSCNPlaying
@end

static void Told(void (^block)(void)) { dispatch_async(dispatch_get_main_queue(), block); }

@implementation FSCNAnimations {
    NSMutableArray<FSCNPlaying *> *_playing, *_changes;
}
- (instancetype)init
{
    if ((self = [super init])) {
        _playing = [NSMutableArray new];
        _changes = [NSMutableArray new];
    }
    return self;
}
- (void)add:(SCNAnimationPlayer *)player key:(NSString *)key
{
    FSCNPlaying *p = [FSCNPlaying new];
    p->key = [key copy] ?: NSUUID.UUID.UUIDString;
    p->player = player;
    FSCNLock();
    if (key) [self remove:key over:0];
    if (seen) p->waiter = FSCNWaiter();
    [_playing addObject:p];
    FSCNUnlock();
}
- (void)copyTo:(FSCNAnimations *)other
{
    FSCNLock();
    for (FSCNPlaying *p in _playing) if (!p->fades) [other add:[p->player copy] key:p->key];
    FSCNUnlock();
}
- (NSArray<NSString *> *)keys
{
    NSMutableArray *keys = [NSMutableArray new];
    FSCNLock();
    for (FSCNPlaying *p in _playing) if (!p->fades) [keys addObject:p->key];
    FSCNUnlock();
    return keys;
}
- (BOOL)changing { return _changes.count > 0; }
- (SCNAnimationPlayer *)playerForKey:(NSString *)key
{
    SCNAnimationPlayer *found = nil;
    FSCNLock();
    for (FSCNPlaying *p in _playing) if (!p->fades && [p->key isEqualToString:key]) found = p->player;
    FSCNUnlock();
    return found;
}
/* Who is told gets no receiver, and nobody is told that a block's animation began: that's how macOS does it. */
static void Ended(FSCNPlaying *p, BOOL finished)
{
    SCNAnimation *a = p->player.animation;
    SCNAnimationDidStopBlock block = a.animationDidStop;
    CAAnimation *source = a._finchValues;
    id delegate = source.delegate;
    if (block) Told(^{ block(a, (id _Nonnull)nil, finished); });
    if ([delegate respondsToSelector:@selector(animationDidStop:finished:)]) Told(^{ [delegate animationDidStop:source finished:finished]; });
    p->waiter = nil;
}
- (void)remove:(NSString *)key over:(double)duration
{
    FSCNLock();
    for (FSCNPlaying *p in [_playing copy]) {
        if (p->fades || (key && ![p->key isEqualToString:key])) continue;
        p->fades = YES;
        p->fadeDuration = duration;
    }
    FSCNUnlock();
}

/* The events between the last frame and this one. */
static void Events(FSCNPlaying *p, id node, double x, long cycle)
{
    SCNAnimationPlayer *player = p->player;
    double was = player->_progress;
    long round = player->_cycle;
    player->_progress = x;
    player->_cycle = cycle;
    SCNAnimation *a = player.animation;
    NSArray<SCNAnimationEvent *> *events = a.animationEvents;
    if (!events.count) return;
    BOOL reverses = p->clip->reverses;
    void (^pass)(double, double) = ^(double from, double to) {
        BOOL back = to < from;
        NSArray *order = [events sortedArrayUsingDescriptors:@[ [NSSortDescriptor sortDescriptorWithKey:@"_finchTime" ascending:!back] ]];
        for (SCNAnimationEvent *e in order) {
            CGFloat t = e._finchTime;
            if (e._finchBlock && (back ? t < from && t >= to : t > from && t <= to)) e._finchBlock(a, node, back);
        }
    };
    if (round == cycle) {
        pass(was, x);
        return;
    }
    BOOL back = reverses ? (round & 1) : 0;
    if (p->clip->speed < 0) back = !back;
    pass(was, back ? 0 : 1);
    if (reverses) back = !back;
    pass(back ? 1 : reverses ? 0 : -1, x);
}

- (void)change:(NSString *)name of:(id<FSCNAnimated>)object
{
    /* What shares a node's transform is replaced together. */
    NSArray *turns = @[ @"rotation", @"orientation", @"eulerAngles" ];
    BOOL all = [name isEqualToString:@"transform"], turn = [turns containsObject:name], moves = turn || [name isEqualToString:@"position"] || [name isEqualToString:@"scale"];
    double duration = 0;
    CAMediaTimingFunction *timing = nil;
    int depth = 0;
    BOOL moving = FSCNOpenTransaction(&duration, &timing, &depth);
    FSCNPlace place = { .object = FSCNPresented(object), .key = name, .parts = @[] };
    BOOL readable = moving && Open(&place);
    for (FSCNPlaying *p in [_changes copy]) {
        NSString *other = p->changed;
        BOOL same = [other isEqualToString:name] || (turn && [turns containsObject:other]) || (moves && [other isEqualToString:@"transform"])
                 || (all && ([turns containsObject:other] || [@[ @"position", @"scale" ] containsObject:other]));
        if (same) [_changes removeObjectIdenticalTo:p];
    }
    if (!readable || place.value.kind == FSCNObject) return;
    FSCNPlaying *p = [FSCNPlaying new];
    p->changed = name;
    p->from = place.value;
    p->duration = duration;
    p->eased = YES;
    if (!timing) timing = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionDefault];
    [timing getControlPointAtIndex:1 values:p->curve];
    [timing getControlPointAtIndex:2 values:p->curve + 2];
    p->object = object;
    p->waiter = FSCNWaiter();
    p->begun = NAN;
    [_changes addObject:p];
    if (!shown && ![(id)object isKindOfClass:SCNNode.class]) shown = [object _finchShownCopy];      /* until the next frame it's as it was */
    FSCNPend(p);
}
- (void)dropChange:(FSCNPlaying *)p { [_changes removeObjectIdenticalTo:p]; }

- (void)runOn:(id<FSCNAnimated>)object update:(FSCNFrameUpdate *)u paused:(BOOL)resting
{
    for (FSCNPlaying *p in [_changes copy]) {
        FSCNPlace place = { .object = shown ?: object, .key = p->changed, .parts = @[] };
        if (!Open(&place)) continue;
        double x = 0;
        if (p->committed) {
            /* a renderer with a clock of its own starts it at its next frame */
            if (isnan(p->begun)) p->begun = fabs(u->time - CACurrentMediaTime()) > 60 ? u->time : p->start;
            x = (u->time - p->begun) / p->duration;
            if (x >= 1) {
                [_changes removeObjectIdenticalTo:p];
                continue;
            }
            x = Ease(p->curve, x);
        }
        place.value = Mix(p->from, place.value, x);
        if (!shown) place.object = shown = [object _finchShownCopy];
        Write(&place);
    }
    for (FSCNPlaying *p in [_playing copy]) {
        SCNAnimationPlayer *player = p->player;
        SCNAnimation *a = player.animation;
        if (p->fades && !p->told) {
            p->told = YES;
            Ended(p, NO);
        }
        if (p->fades && (!(p->fadeDuration > 0) || !player->_begun)) {
            [_playing removeObjectIdenticalTo:p];
            continue;
        }
        if (!a || (player->_paused && !player->_begun) || ![_playing containsObject:p]) continue;
        if (!p->clip || p->version != a._finchVersion) {
            p->clip = Clip([a _finchCAAnimation]);
            p->version = a._finchVersion;
        }
        FSCNClip *clip = p->clip;
        SCNAnimationPlayer *shownPlayer = FSCNPresented(player);
        BOOL paused = resting || (player->_paused && !player->_leaving);
        if (!player->_begun) {
            player->_begun = YES;
            player->_ended = player->_rested = NO;
            player->_elapsed = clip->begin != 0 ? u->time - clip->begin : 0;
            player->_progress = -1;
            player->_cycle = 0;
            CAAnimation *source = a._finchValues;
            id delegate = source.delegate;
            if ([delegate respondsToSelector:@selector(animationDidStart:)]) Told(^{ [delegate animationDidStart:source]; });
        } else if (!paused && !player->_rested) {
            double passed = u->time - player->_last;
            player->_elapsed += passed * shownPlayer.speed;
            if (player->_leaving) player->_leaveElapsed += passed;
            if (p->fades) p->faded += passed;
        }
        player->_last = u->time;
        player->_rested = NO;
        if (a.usesSceneTimeBase) player->_elapsed = u->sceneTime - clip->begin;
        double weight = shownPlayer.blendFactor;
        if (player->_leaving) {
            weight *= 1 - player->_leaveElapsed / player->_leaveDuration;
            if (player->_leaveElapsed >= player->_leaveDuration) {
                [player stop];
                continue;
            }
        }
        if (p->fades) {
            weight *= 1 - p->faded / p->fadeDuration;
            if (p->faded >= p->fadeDuration) {
                [_playing removeObjectIdenticalTo:p];
                continue;
            }
        }
        double elapsed = player->_elapsed * fabs(clip->speed), total = Total(clip), x, own;
        long cycle;
        BOOL over = elapsed >= total && !a.usesSceneTimeBase, leaves = over && a.removedOnCompletion;
        if (!leaves) {
            if (!Play(clip, object, u, elapsed, weight)) continue;
        } else if (!Play(clip, object, u, NAN, 0)) continue;
        if (Locate(clip, MIN(elapsed, total), &x, &cycle, &own)) {
            double at = MIN(elapsed, total) + clip->offset;
            if (clip->reverses) cycle = (long)floor(at / clip->duration);
            else if (at <= clip->duration) cycle = 0;
            if (over && x == 0 && cycle != player->_cycle && !clip->reverses) {         /* the end of the last round */
                x = clip->speed < 0 ? 0 : 1;
                cycle = player->_cycle;
            }
            if (!player->_ended) Events(p, object, x, cycle);
        }
        if (!over || player->_ended) continue;
        player->_ended = YES;
        if (a.appliedOnCompletion) {        /* the value it ends with is the object's own from now on */
            BOOL was = clip->fillsForward;
            clip->fillsForward = YES;
            Play(clip, object, u, total * (1 + 1e-9) + 1e-9, weight);
            clip->fillsForward = was;
            id<FSCNAnimated> target;
            NSString *key;
            NSArray *parts;
            if (clip->path && Resolve(object, clip->path, &target, &key, &parts)) {
                FSCNAnimations *with = [target _finchAnimations:NO];
                FSCNPlace end = { .object = with->shown ?: target, .key = key, .parts = parts }, own = { .object = target, .key = key, .parts = parts };
                if (Open(&end) && Open(&own)) {
                    own.value = end.value;
                    Write(&own);
                }
            }
        }
        if (leaves) [_playing removeObjectIdenticalTo:p];
        if (!p->told) Ended(p, YES);
    }
}
@end

#pragma mark - A transaction's changes

void FSCNWillChange(id<FSCNAnimated> object, NSString *key)
{
    FSCNAnimations *a = [object _finchAnimations:NO];
    if (!a || !a->seen) return;
    FSCNLock();
    [a change:key of:object];
    FSCNUnlock();
}
void FSCNBegin(NSArray<FSCNPlaying *> *changes)
{
    double now = CACurrentMediaTime();
    for (FSCNPlaying *p in changes) {
        p->committed = YES;
        p->start = now;
        id<FSCNAnimated> object = p->object;
        FSCNPlace place = { .object = object, .key = p->changed, .parts = @[] };
        if (object && Open(&place) && place.value.kind != FSCNObject && !Same(&place.value, &p->from)) continue;
        [[object _finchAnimations:NO] dropChange:p];        /* nothing moves */
    }
}
id FSCNPresented(id<FSCNAnimated> object)
{
    if ([(id)object isKindOfClass:SCNNode.class]) return [(SCNNode *)object presentationNode];
    FSCNAnimations *a = [object _finchAnimations:NO];
    if (!a) return object;
    FSCNLock();
    id shown = a->shown;
    FSCNUnlock();
    return shown ?: object;
}

/* The setters of what can be moved say so first. (From the first frame on: before it nothing has been seen.) */
static void Watch(Class class, NSArray<NSString *> *names)
{
    for (NSString *name in names) {
        NSString *setter = [NSString stringWithFormat:@"set%@%@:", [name substringToIndex:1].uppercaseString, [name substringFromIndex:1]];
        SEL selector = NSSelectorFromString(setter);
        Method method = class_getInstanceMethod(class, selector);
        if (!method) continue;
        IMP own = method_getImplementation(method);
        char type[256];
        method_getArgumentType(method, 2, type, sizeof type);
        id block = nil;
        if (type[0] == 'd') block = ^(id self, double v) { FSCNWillChange(self, name); ((void (*)(id, SEL, double))own)(self, selector, v); };
        else if (type[0] == 'q') block = ^(id self, long v) { FSCNWillChange(self, name); ((void (*)(id, SEL, long))own)(self, selector, v); };
        else if (type[0] == '@') block = ^(id self, id v) { FSCNWillChange(self, name); ((void (*)(id, SEL, id))own)(self, selector, v); };
        else if (!strncmp(type, @encode(SCNMatrix4), 14)) block = ^(id self, SCNMatrix4 v) { FSCNWillChange(self, name); ((void (*)(id, SEL, SCNMatrix4))own)(self, selector, v); };
        if (block) class_replaceMethod(class, selector, imp_implementationWithBlock(block), method_getTypeEncoding(method));
    }
}
static void WatchAll(void)
{
    @autoreleasepool {
        Watch(SCNLight.class, @[ @"color", @"shadowColor", @"temperature", @"intensity", @"shadowRadius", @"shadowBias", @"maximumShadowDistance", @"orthographicScale", @"zNear", @"zFar",
                                 @"attenuationStartDistance", @"attenuationEndDistance", @"attenuationFalloffExponent", @"spotInnerAngle", @"spotOuterAngle" ]);
        Watch(SCNCamera.class, @[ @"fieldOfView", @"zNear", @"zFar", @"orthographicScale", @"focusDistance", @"fStop", @"motionBlurIntensity", @"screenSpaceAmbientOcclusionIntensity",
                                  @"screenSpaceAmbientOcclusionRadius", @"screenSpaceAmbientOcclusionBias", @"screenSpaceAmbientOcclusionDepthThreshold", @"screenSpaceAmbientOcclusionNormalThreshold",
                                  @"exposureOffset", @"averageGray", @"whitePoint", @"minimumExposure", @"maximumExposure", @"bloomThreshold", @"bloomIterationSpread", @"bloomIntensity", @"bloomBlurRadius",
                                  @"vignettingPower", @"vignettingIntensity", @"colorFringeStrength", @"colorFringeIntensity", @"saturation", @"contrast", @"grainIntensity", @"grainScale",
                                  @"whiteBalanceTemperature", @"whiteBalanceTint" ]);
        Watch(SCNMaterial.class, @[ @"shininess", @"transparency", @"fresnelExponent" ]);
        Watch(SCNMaterialProperty.class, @[ @"contents", @"intensity", @"contentsTransform" ]);
        Watch(SCNConstraint.class, @[ @"influenceFactor" ]);
        for (Class shape in @[ SCNPlane.class, SCNBox.class, SCNPyramid.class, SCNSphere.class, SCNCylinder.class, SCNCone.class, SCNTube.class, SCNCapsule.class, SCNTorus.class,
                               SCNFloor.class, SCNText.class, SCNShape.class ])
            Watch(shape, [[shape _finchNumbers] arrayByAddingObjectsFromArray:[shape _finchCounts]]);
    }
}

#pragma mark - A frame

@implementation FSCNFrameUpdate { NSMutableArray<id<FSCNAnimated>> *_objects; NSMutableArray<FSCNAnimations *> *_inner; NSMutableIndexSet *_paused; }
- (instancetype)init
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{ WatchAll(); });
    if ((self = [super init])) {
        _objects = [NSMutableArray new];
        _inner = [NSMutableArray new];
        constrained = [NSMutableArray new];
        sounding = [NSMutableArray new];
        _paused = [NSMutableIndexSet new];
    }
    return self;
}
- (void)add:(id<FSCNAnimated>)object paused:(BOOL)paused
{
    FSCNAnimations *a = [object _finchAnimations:YES];
    if (a->update == self) return;      /* shared between nodes */
    a->update = self;
    a->seen = YES;
    a->shown = nil;
    if (paused) [_paused addIndex:_objects.count];
    [_objects addObject:object];
}
- (void)collect:(id<FSCNAnimated>)object paused:(BOOL)paused
{
    if (!object) return;
    if ([object respondsToSelector:@selector(_finchCollect:paused:)]) [object _finchCollect:self paused:paused];
    [self add:object paused:paused];
}
/* What is in an object comes before it, and so is done when the object is put together. */
- (void)run
{
    [_objects enumerateObjectsUsingBlock:^(id<FSCNAnimated> each, NSUInteger i, BOOL *stop) {
        FSCNAnimations *a = [each _finchAnimations:NO];
        /* a player's own animations */
        for (NSString *key in a.keys) {
            SCNAnimationPlayer *player = [a playerForKey:key];
            FSCNAnimations *inner = [player _finchAnimations:NO];
            if (!inner || inner->update == self) continue;
            inner->update = self;
            inner->shown = nil;
            [self->_inner addObject:inner];
            [inner runOn:player update:self paused:NO];
        }
        [a runOn:each update:self paused:[self->_paused containsIndex:i]];
    }];
    for (id<FSCNAnimated> each in _objects) if ([each respondsToSelector:@selector(_finchCompose)]) [each _finchCompose];
    for (id<FSCNAnimated> each in _objects) {
        FSCNAnimations *a = [each _finchAnimations:NO];
        a->update = nil;
    }
    for (FSCNAnimations *a in _inner) a->update = nil;
}
@end
