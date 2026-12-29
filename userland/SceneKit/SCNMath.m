/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* SceneKit: vectors, matrices and a node's transform. */
#import "SCN_Finch.h"
#import <GLKit/GLKMatrix4.h>

const SCNVector3 SCNVector3Zero = { 0, 0, 0 };
const SCNVector4 SCNVector4Zero = { 0, 0, 0, 0 };
const SCNMatrix4 SCNMatrix4Identity = { 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1 };

bool SCNVector3EqualToVector3(SCNVector3 a, SCNVector3 b) { return a.x == b.x && a.y == b.y && a.z == b.z; }
bool SCNVector4EqualToVector4(SCNVector4 a, SCNVector4 b) { return a.x == b.x && a.y == b.y && a.z == b.z && a.w == b.w; }
bool SCNMatrix4IsIdentity(SCNMatrix4 m) { return CATransform3DIsIdentity(m); }
bool SCNMatrix4EqualToMatrix4(SCNMatrix4 a, SCNMatrix4 b) { return CATransform3DEqualToTransform(a, b); }
SCNMatrix4 SCNMatrix4MakeRotation(CGFloat angle, CGFloat x, CGFloat y, CGFloat z) { return CATransform3DMakeRotation(angle, x, y, z); }
SCNMatrix4 SCNMatrix4Scale(SCNMatrix4 m, CGFloat x, CGFloat y, CGFloat z) { return CATransform3DScale(m, x, y, z); }
SCNMatrix4 SCNMatrix4Rotate(SCNMatrix4 m, CGFloat angle, CGFloat x, CGFloat y, CGFloat z) { return CATransform3DRotate(m, angle, x, y, z); }
SCNMatrix4 SCNMatrix4Invert(SCNMatrix4 m) { return CATransform3DInvert(m); }
SCNMatrix4 SCNMatrix4Mult(SCNMatrix4 a, SCNMatrix4 b) { return CATransform3DConcat(a, b); }

GLKMatrix4 SCNMatrix4ToGLKMatrix4(SCNMatrix4 m)
{
    GLKMatrix4 r;
    const CGFloat *from = &m.m11;
    for (int i = 0; i < 16; i++) r.m[i] = (float)from[i];
    return r;
}

SCNMatrix4 SCNMatrix4FromGLKMatrix4(GLKMatrix4 m)
{
    SCNMatrix4 r;
    CGFloat *to = &r.m11;
    for (int i = 0; i < 16; i++) to[i] = m.m[i];
    return r;
}

@implementation NSValue (SceneKitAdditions)
+ (NSValue *)valueWithSCNVector3:(SCNVector3)v { return [NSValue valueWithRect:NSMakeRect(v.x, v.y, v.z, 0)]; }
+ (NSValue *)valueWithSCNVector4:(SCNVector4)v { return [NSValue valueWithRect:NSMakeRect(v.x, v.y, v.z, v.w)]; }
+ (NSValue *)valueWithSCNMatrix4:(SCNMatrix4)v { return [NSValue valueWithCATransform3D:v]; }
- (BOOL)_finchGet:(void *)value size:(NSUInteger)size
{
    NSUInteger own = 0;
    NSGetSizeAndAlignment(self.objCType, &own, NULL);
    if (own != size) return NO;
    [self getValue:value size:size];
    return YES;
}
- (SCNVector4)SCNVector4Value
{
    SCNVector4 v = SCNVector4Zero;
    [self _finchGet:&v size:sizeof v];
    return v;
}
- (SCNVector3)SCNVector3Value
{
    SCNVector3 v = SCNVector3Zero;
    if ([self _finchGet:&v size:sizeof v]) return v;
    SCNVector4 four = self.SCNVector4Value;
    return (SCNVector3){ four.x, four.y, four.z };
}
- (SCNMatrix4)SCNMatrix4Value
{
    SCNMatrix4 m = SCNMatrix4Identity;
    [self _finchGet:&m size:sizeof m];
    return m;
}
@end

#pragma mark - A node's transform

const FSCNTransform FSCNTransformIdentity = {
    .scale = { 1, 1, 1 }, .rotation = { 0, 0, 0, 1 }, .kind = FSCNQuaternion,
    .matrix = { { { 1, 0, 0, 0 }, { 0, 1, 0, 0 }, { 0, 0, 1, 0 }, { 0, 0, 0, 1 } } },
};

static simd_float4 Product(simd_float4 a, simd_float4 b) { return simd_mul(simd_quaternion(a), simd_quaternion(b)).vector; }

static simd_float4 EulerQuaternion(simd_float3 e)
{
    simd_float4 x = { sinf(e.x / 2), 0, 0, cosf(e.x / 2) }, y = { 0, sinf(e.y / 2), 0, cosf(e.y / 2) }, z = { 0, 0, sinf(e.z / 2), cosf(e.z / 2) };
    return Product(Product(z, y), x);
}

static simd_float4 AxisAngleQuaternion(simd_float4 r)
{
    float length = simd_length(r.xyz);
    if (!(length > 0)) return simd_make_float4(0, 0, 0, 1);
    return simd_make_float4(r.xyz / length * sinf(r.w / 2), cosf(r.w / 2));
}

simd_float3x3 FSCNQuaternionMatrix(simd_float4 q)
{
    float x = q.x, y = q.y, z = q.z, w = q.w;
    return (simd_float3x3){ {
        { 1 - 2 * (y * y + z * z), 2 * (x * y + w * z), 2 * (x * z - w * y) },
        { 2 * (x * y - w * z), 1 - 2 * (x * x + z * z), 2 * (y * z + w * x) },
        { 2 * (x * z + w * y), 2 * (y * z - w * x), 1 - 2 * (x * x + y * y) },
    } };
}

/* x first, then y, then z */
static simd_float3x3 EulerMatrix(simd_float3 e)
{
    float sx = sinf(e.x), cx = cosf(e.x), sy = sinf(e.y), cy = cosf(e.y), sz = sinf(e.z), cz = cosf(e.z);
    return (simd_float3x3){ {
        { cy * cz, cy * sz, -sy },
        { sx * sy * cz - cx * sz, sx * sy * sz + cx * cz, sx * cy },
        { cx * sy * cz + sx * sz, cx * sy * sz - sx * cz, cx * cy },
    } };
}

simd_float4 FSCNTransformQuaternion(const FSCNTransform *t)
{
    switch (t->kind) {
    case FSCNEuler: return EulerQuaternion(t->rotation.xyz);
    case FSCNAxisAngle: return AxisAngleQuaternion(t->rotation);
    case FSCNQuaternion: break;
    }
    return t->rotation;
}

simd_float4 FSCNTransformAxisAngle(const FSCNTransform *t)
{
    if (t->kind == FSCNAxisAngle) return t->rotation;
    simd_float4 q = FSCNTransformQuaternion(t);
    /* (of a quaternion longer than 1 the angle isn't a number, as on macOS) */
    float s = sqrtf(1 - q.w * q.w);
    return simd_make_float4(s > 0 ? q.xyz / s : q.xyz, 2 * acosf(q.w));
}

simd_float3 FSCNTransformEuler(const FSCNTransform *t)
{
    if (t->kind == FSCNEuler) return t->rotation.xyz;
    simd_float4 q = FSCNTransformQuaternion(t);
    float x = q.x, y = q.y, z = q.z, w = q.w, norm = simd_length_squared(q);
    if (!(norm > 0)) return simd_make_float3(0, 0, 0);
    return simd_make_float3(atan2f(2 * (w * x + y * z), w * w - x * x - y * y + z * z),
                            asinf(simd_clamp(-2 * (x * z - w * y) / norm, -1.0f, 1.0f)),
                            atan2f(2 * (x * y + w * z), w * w + x * x - y * y - z * z));
}

simd_float4x4 FSCNTransformMatrix(const FSCNTransform *t)
{
    if (t->hasMatrix) return t->matrix;
    simd_float3x3 r = t->kind == FSCNEuler ? EulerMatrix(t->rotation.xyz) : FSCNQuaternionMatrix(FSCNTransformQuaternion(t));
    return (simd_float4x4){ {
        simd_make_float4(r.columns[0], 0) * t->scale.x,
        simd_make_float4(r.columns[1], 0) * t->scale.y,
        simd_make_float4(r.columns[2], 0) * t->scale.z,
        simd_make_float4(t->position, 1),
    } };
}

/* The lengths of the axes, turned round if the matrix mirrors, and the axes without them. */
static simd_float3 Axes(simd_float4x4 m, simd_float3x3 *axes)
{
    simd_float3 x = m.columns[0].xyz, y = m.columns[1].xyz, z = m.columns[2].xyz;
    simd_float3 scale = { simd_length(x), simd_length(y), simd_length(z) };
    float volume = simd_dot(simd_cross(x, y), z);
    if (volume < 0) scale = -scale;
    if (volume == 0) {
        *axes = matrix_identity_float3x3;
        return simd_make_float3(0, 0, 0);
    }
    *axes = (simd_float3x3){ { x / scale.x, y / scale.y, z / scale.z } };
    return scale;
}

simd_float4 FSCNMatrixQuaternion(simd_float4x4 m)
{
    simd_float3x3 axes;
    Axes(m, &axes);
    return simd_quaternion(axes).vector;
}

void FSCNTransformSetMatrix(FSCNTransform *t, simd_float4x4 m)
{
    simd_float3x3 axes;
    t->scale = Axes(m, &axes);
    t->rotation = simd_quaternion(axes).vector;
    t->kind = FSCNQuaternion;
    t->position = m.columns[3].xyz;
    t->matrix = m;
    t->hasMatrix = YES;
}

#pragma mark - Archives

void FSCNEncodeFloats(NSCoder *c, NSString *key, const float *values, NSUInteger count)
{
    [c encodeBytes:(const uint8_t *)values length:count * sizeof(float) forKey:key];
}

BOOL FSCNDecodeFloats(NSCoder *c, NSString *key, float *values, NSUInteger count)
{
    if (![c containsValueForKey:key]) return NO;
    NSUInteger length = 0;
    const uint8_t *bytes = [c decodeBytesForKey:key returnedLength:&length];
    if (!bytes || length != count * sizeof(float)) return NO;
    memcpy(values, bytes, length);
    return YES;
}

/* An archive may hold a string, a number or data where something else belongs, whatever classes are asked for: nothing is
 * taken before its class was looked at. */
id FSCNTakeAny(NSCoder *c, NSSet<Class> *classes, NSString *key)
{
    id value = [c decodeObjectOfClasses:classes forKey:key];
    for (Class one in classes) if ([value isKindOfClass:one]) return value;
    return nil;
}
id FSCNTake(NSCoder *c, Class class, NSString *key) { return FSCNTakeAny(c, [NSSet setWithObject:class], key); }
NSArray *FSCNTakeList(NSCoder *c, Class class, NSString *key)
{
    NSArray *all = [c decodeObjectOfClasses:[NSSet setWithObjects:NSArray.class, class, nil] forKey:key];
    if (![all isKindOfClass:NSArray.class]) return nil;
    for (id one in all) if (![one isKindOfClass:class]) return nil;
    return all;
}
NSSet<Class> *FSCNAttributeClasses(void)
{
    return [NSSet setWithObjects:NSString.class, NSNumber.class, NSData.class, NSDate.class, NSArray.class, NSDictionary.class, NSValue.class,
                                 NSURL.class, NSColor.class, nil];
}
