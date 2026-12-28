/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * SceneKit: constraints at work. After a frame's animations each constraint, in the order in which they were given to
 * their nodes, changes what shows of its node. What an incremental constraint makes of it is where the next frame
 * starts; the others start again from where the node was before them.
 */
#import "SCN_Finch.h"

static simd_float4 Turned(simd_float4 a, simd_float4 b) { return simd_mul(simd_quaternion(a), simd_quaternion(b)).vector; }
static simd_float4 Toward(simd_float4 from, simd_float4 to, float x) { return x == 1 ? to : simd_slerp(simd_quaternion(from), simd_quaternion(to), x).vector; }
/* The shortest turn from one direction to another. */
static simd_float4 Arc(simd_float3 from, simd_float3 to)
{
    from = simd_normalize(from);
    to = simd_normalize(to);
    if (simd_dot(from, to) < -0.999999f) {
        simd_float3 across = simd_cross(from, fabsf(from.y) < 0.9f ? simd_make_float3(0, 1, 0) : simd_make_float3(1, 0, 0));
        return simd_quaternion((float)M_PI, simd_normalize(across)).vector;
    }
    return simd_quaternion(from, to).vector;
}
static simd_float4 Basis(simd_float3 x, simd_float3 y, simd_float3 z) { return simd_quaternion(simd_matrix(x, y, z)).vector; }

static simd_float4x4 World(SCNNode *n) { return [n.presentationNode _finchWorld]; }
static simd_float3 Place(SCNNode *n) { return World(n).columns[3].xyz; }
static simd_float4 Facing(SCNNode *n) { return FSCNMatrixQuaternion(World(n)); }
static simd_float4x4 Around(SCNNode *n)
{
    SCNNode *parent = n.parentNode;
    return parent ? World(parent) : matrix_identity_float4x4;
}
static void Move(SCNNode *n, simd_float3 to, BOOL keep)
{
    FSCNTransform t = [n _finchShownTransform];
    t.position = simd_mul(simd_inverse(Around(n)), simd_make_float4(to, 1)).xyz;
    t.hasMatrix = NO;
    [n _finchShow:t keep:keep];
}
static void Turn(SCNNode *n, simd_float4 to, BOOL keep)
{
    FSCNTransform t = [n _finchShownTransform];
    t.rotation = Turned(simd_conjugate(simd_quaternion(FSCNMatrixQuaternion(Around(n)))).vector, to);
    t.kind = FSCNQuaternion;
    t.hasMatrix = NO;
    [n _finchShow:t keep:keep];
}

@implementation SCNConstraint (Solving)
- (void)_finchSolve:(SCNNode *)n eye:(SCNNode *)eye time:(double)time influence:(float)influence {}
@end

@implementation SCNLookAtConstraint (Solving)
- (void)_finchSolve:(SCNNode *)n eye:(SCNNode *)eye time:(double)time influence:(float)influence
{
    SCNNode *target = self.target;
    if (!target) return;
    simd_float3 way = simd_mul(World(target), simd_make_float4(F3(self.targetOffset), 1)).xyz - Place(n), front = F3(self.localFront);
    if (!(simd_length(way) > 0) || !(simd_length(front) > 0)) return;
    way = simd_normalize(way);
    simd_float4 is = Facing(n), to;
    if (self.gimbalLockEnabled) {
        simd_float3 z = -way, x = simd_cross(F3(self.worldUp), z);
        if (!(simd_length(x) > 1e-6f)) return;
        x = simd_normalize(x);
        to = Turned(Basis(x, simd_cross(z, x), z), Arc(front, simd_make_float3(0, 0, -1)));
    } else to = Turned(Arc(simd_act(simd_quaternion(is), front), way), is);
    Turn(n, Toward(is, to, influence), self.incremental);
}
@end

@implementation SCNBillboardConstraint (Solving)
- (void)_finchSolve:(SCNNode *)n eye:(SCNNode *)eye time:(double)time influence:(float)influence
{
    SCNBillboardAxis axes = self.freeAxes & SCNBillboardAxisAll;
    if (!eye || !axes) return;
    simd_float4 to = Facing(eye), is = Facing(n);
    if (axes != SCNBillboardAxisAll) {
        /* With some axes free, macOS turns the node like this, also where that is its back. */
        simd_float3x3 m = FSCNQuaternionMatrix(to);
        simd_float3 x = { 1, 0, 0 }, y = { 0, 1, 0 }, z = { 0, 0, 1 };
        switch ((NSUInteger)axes) {
        case SCNBillboardAxisX: z = simd_make_float3(0, -m.columns[2].y, -m.columns[2].z); y = simd_cross(z, x); break;
        case SCNBillboardAxisY: z = simd_make_float3(m.columns[2].x, 0, m.columns[2].z); x = simd_cross(y, z); break;
        case SCNBillboardAxisZ: y = simd_make_float3(-m.columns[1].x, -m.columns[1].y, 0); x = simd_cross(y, z); break;
        case SCNBillboardAxisX | SCNBillboardAxisY: z = m.columns[2]; x = simd_cross(y, z); y = simd_cross(z, x); break;
        case SCNBillboardAxisX | SCNBillboardAxisZ: y = m.columns[1]; x = simd_cross(y, z); z = simd_cross(x, y); break;
        case SCNBillboardAxisY | SCNBillboardAxisZ: z = m.columns[2]; y = simd_cross(x, z); x = simd_cross(y, z); break;
        }
        if (!(simd_length(x) > 1e-6f) || !(simd_length(y) > 1e-6f) || !(simd_length(z) > 1e-6f)) return;
        to = Basis(simd_normalize(x), simd_normalize(y), simd_normalize(z));
    }
    Turn(n, Toward(is, to, influence), self.incremental);
}
@end

@implementation SCNTransformConstraint (Solving)
- (void)_finchSolve:(SCNNode *)n eye:(SCNNode *)eye time:(double)time influence:(float)influence
{
    BOOL world = self._finchWorldSpace, keep = self.incremental;
    FSCNTransform t = [n _finchShownTransform];
    if (self._finchKind == FSCNPosition) {
        simd_float3 is = world ? Place(n) : t.position;
        simd_float3 to = F3(((SCNVector3 (^)(SCNNode *, SCNVector3))self._finchBlock)(n, V3(is)));
        to = is + (to - is) * influence;
        if (world) {
            Move(n, to, keep);
            return;
        }
        t.position = to;
    } else if (self._finchKind == FSCNOrientation) {
        simd_float4 is = world ? Facing(n) : FSCNTransformQuaternion(&t);
        simd_float4 to = Toward(is, F4(((SCNQuaternion (^)(SCNNode *, SCNQuaternion))self._finchBlock)(n, V4(is))), influence);
        if (world) {
            Turn(n, to, keep);
            return;
        }
        t.rotation = to;
        t.kind = FSCNQuaternion;
    } else {
        simd_float4x4 is = world ? World(n) : FSCNTransformMatrix(&t);
        simd_float4x4 to = SCNMatrix4ToMat4(((SCNMatrix4 (^)(SCNNode *, SCNMatrix4))self._finchBlock)(n, SCNMatrix4FromMat4(is)));
        if (world) to = simd_mul(simd_inverse(Around(n)), to);
        FSCNTransform end = FSCNTransformIdentity;
        FSCNTransformSetMatrix(&end, to);
        if (influence != 1) {
            end.position = t.position + (end.position - t.position) * influence;
            end.scale = t.scale + (end.scale - t.scale) * influence;
            end.rotation = Toward(FSCNTransformQuaternion(&t), FSCNTransformQuaternion(&end), influence);
            end.kind = FSCNQuaternion;
            end.hasMatrix = NO;
        }
        [n _finchShow:end keep:keep];
        return;
    }
    t.hasMatrix = NO;
    [n _finchShow:t keep:keep];
}
@end

@implementation SCNReplicatorConstraint (Solving)
- (void)_finchSolve:(SCNNode *)n eye:(SCNNode *)eye time:(double)time influence:(float)influence
{
    SCNNode *target = self.target;
    if (!target) return;
    BOOL keep = self.incremental;
    if (self.replicatesPosition) {
        simd_float3 is = Place(n);
        Move(n, is + (Place(target) + F3(self.positionOffset) - is) * influence, keep);
    }
    if (self.replicatesOrientation) Turn(n, Toward(Facing(n), Turned(Facing(target), F4(self.orientationOffset)), influence), keep);
    if (self.replicatesScale) {
        FSCNTransform own = FSCNTransformIdentity, around = FSCNTransformIdentity, t = [n _finchShownTransform];
        FSCNTransformSetMatrix(&own, World(target));
        FSCNTransformSetMatrix(&around, Around(n));
        simd_float3 to = own.scale * F3(self.scaleOffset) / around.scale;
        t.scale += (to - t.scale) * influence;
        t.hasMatrix = NO;
        [n _finchShow:t keep:keep];
    }
}
@end

@implementation SCNDistanceConstraint (Solving)
- (void)_finchSolve:(SCNNode *)n eye:(SCNNode *)eye time:(double)time influence:(float)influence
{
    SCNNode *target = self.target;
    if (!target) return;
    simd_float3 from = Place(target), is = Place(n), way = is - from;
    float far = simd_length(way), wanted = MAX(MIN(far, (float)self.maximumDistance), (float)self.minimumDistance);
    if (wanted == far) return;
    /* on the very spot any way out is as good as another */
    simd_float3 to = from + (far > 0 ? way / far : simd_make_float3(0, 1, 0)) * wanted;
    Move(n, is + (to - is) * influence, self.incremental);
}
@end

/* How a node moved until now, for a constraint that needs to know. */
@interface FSCNMotion : NSObject {
@public
    simd_float3 place, velocity;
    float cruise;               /* the speed at which it came near its target */
    double time;
}
@end
@implementation FSCNMotion
@end
@implementation SCNAccelerationConstraint (Solving)
- (void)_finchSolve:(SCNNode *)n eye:(SCNNode *)eye time:(double)time influence:(float)influence
{
    NSMapTable *motions = self._finchMotions;
    FSCNMotion *m = [motions objectForKey:n];
    simd_float3 to = Place(n);
    if (!m) {
        [motions setObject:m = [FSCNMotion new] forKey:n];
        m->place = to;
        m->time = time;
        return;
    }
    float dt = (float)(time - m->time);
    m->time = time;
    if (!(dt > 0)) {
        Move(n, m->place, self.incremental);
        return;
    }
    simd_float3 way = to - m->place, v = way / dt;
    float far = simd_length(way), slow = (float)self.decelerationDistance, fastest = (float)self.maximumLinearVelocity, most = (float)self.maximumLinearAcceleration * dt;
    if (slow > 0 && far < slow && m->cruise > 0) v = far > 0 ? way / far * m->cruise * (far / slow) * (far / slow) : way;   /* arriving */
    else {
        simd_float3 change = v - m->velocity;
        if (simd_length(change) > most) v = m->velocity + simd_normalize(change) * most;
        if (simd_length(v) > fastest) v = simd_normalize(v) * fastest;
        m->cruise = simd_length(v);
    }
    v *= 1 - (float)self.damping;
    m->velocity = v;
    m->place += v * dt;
    Move(n, to + (m->place - to) * influence, self.incremental);
}
@end

/*
 * The joints between the root and the node turn one after the other, from the node's end, each so that the node comes to
 * lie in the target's direction. The root itself stays. How near is enough, and how often it's tried, are macOS's.
 */
@implementation SCNIKConstraint (Solving)
- (void)_finchSolve:(SCNNode *)n eye:(SCNNode *)eye time:(double)time influence:(float)influence
{
    NSMutableArray<SCNNode *> *joints = [NSMutableArray new];
    SCNNode *root = self.chainRootNode, *p = n.parentNode;
    for (; p && p != root; p = p.parentNode) [joints addObject:p];
    if (!p || !joints.count) return;
    simd_float3 target = F3(self.targetPosition);
    NSUInteger count = joints.count;
    FSCNTransform before[count];
    for (NSUInteger i = 0; i < count; i++) before[i] = [joints[i] _finchShownTransform];
    for (int round = 0; round < 10; round++) {
        float far = 0;
        for (SCNNode *joint in joints) {
            simd_float3 end = Place(n), at = Place(joint), from = end - at, to = target - at;
            far = simd_distance(end, target);
            if (!(simd_length(from) > 1e-6f) || !(simd_length(to) > 1e-6f)) continue;
            Turn(joint, simd_normalize(Turned(Arc(from, to), Facing(joint))), YES);
            float most = (float)([self maxAllowedRotationAngleForJoint:joint] * M_PI / 180);
            FSCNTransform t = [joint _finchShownTransform];
            simd_float4 q = FSCNTransformQuaternion(&t);
            if (q.w < 0) q = -q;
            if (most > 0 && 2 * acosf(MIN(q.w, 1)) > most) {
                t.rotation = simd_make_float4(simd_normalize(q.xyz) * sinf(most / 2), cosf(most / 2));
                t.kind = FSCNQuaternion;
                [joint _finchShow:t keep:YES];
            }
        }
        if (far < 0.9f) break;
    }
    if (influence == 1) return;
    for (NSUInteger i = 0; i < count; i++) {
        FSCNTransform t = [joints[i] _finchShownTransform];
        t.rotation = Toward(FSCNTransformQuaternion(&before[i]), FSCNTransformQuaternion(&t), influence);
        t.kind = FSCNQuaternion;
        [joints[i] _finchShow:t keep:YES];
    }
}
@end

BOOL FSCNActs(SCNConstraint *c) { return c.enabled && [(SCNConstraint *)FSCNPresented(c) influenceFactor] > 0; }
void FSCNSolve(NSArray<SCNNode *> *nodes, SCNNode *eye, double time)
{
    for (SCNNode *n in nodes)
        for (SCNConstraint *c in n.constraints)
            if (FSCNActs(c)) [c _finchSolve:n eye:eye time:time influence:(float)[(SCNConstraint *)FSCNPresented(c) influenceFactor]];
}
/* The one that shows the scene if the app names none. */
SCNNode *FSCNFirstCamera(SCNNode *root)
{
    if (root.camera) return root;
    for (SCNNode *n in root.childNodes) {
        SCNNode *found = FSCNFirstCamera(n);
        if (found) return found;
    }
    return nil;
}
