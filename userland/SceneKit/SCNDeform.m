/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* SceneKit: morphers and skinners, and nodes made into one geometry. */
#import "SCN_Finch.h"

@implementation SCNMorpher {
    NSMutableArray<NSNumber *> *_weights;
    FSCNAnimations *_animations;
}
FSCN_ANIMATABLE
- (id)_finchShownCopy { return [self copy]; }
@synthesize targets = _targets, calculationMode = _calculationMode, unifiesNormals = _unifiesNormals;
- (instancetype)init
{
    if ((self = [super init])) _weights = [NSMutableArray new];
    return self;
}
- (NSArray<SCNGeometry *> *)targets { return _targets ?: @[]; }
/* There's a weight for every target; more of them are kept. */
- (void)_finchFill { while (_weights.count < _targets.count) [_weights addObject:@0.0f]; }
- (void)setTargets:(NSArray<SCNGeometry *> *)targets
{
    _targets = [targets copy];
    [self _finchFill];
}
- (NSArray<NSNumber *> *)weights { return [_weights copy]; }
- (void)setWeights:(NSArray<NSNumber *> *)weights
{
    for (NSUInteger i = 0; i < _weights.count; i++) FSCNWillChange(self, [NSString stringWithFormat:@"weights[%lu]", (unsigned long)i]);
    [_weights removeAllObjects];
    for (NSNumber *w in weights) [_weights addObject:@(w.floatValue)];
    [self _finchFill];
}
- (void)setWeight:(CGFloat)weight forTargetAtIndex:(NSUInteger)index 
{
    if (index >= _weights.count) return;
    FSCNWillChange(self, [NSString stringWithFormat:@"weights[%lu]", (unsigned long)index]);
    _weights[index] = @((float)weight);
}
- (CGFloat)weightForTargetAtIndex:(NSUInteger)index { return index < _weights.count ? _weights[index].floatValue : 0; }
- (NSUInteger)_finchIndex:(NSString *)name { return [self.targets indexOfObjectPassingTest:^BOOL(SCNGeometry *g, NSUInteger i, BOOL *stop) { return [g.name isEqualToString:name]; }]; }
- (void)setWeight:(CGFloat)weight forTargetNamed:(NSString *)name { [self setWeight:weight forTargetAtIndex:[self _finchIndex:name]]; }
- (CGFloat)weightForTargetNamed:(NSString *)name { return [self weightForTargetAtIndex:[self _finchIndex:name]]; }

/* "weights[2]" and "weights["name"]", which animations use. */
- (NSUInteger)_finchIndexInKey:(NSString *)key
{
    if (![key hasPrefix:@"weights["] || ![key hasSuffix:@"]"]) return NSNotFound;
    NSString *inside = [key substringWithRange:NSMakeRange(8, key.length - 9)];
    if (inside.length > 1 && [@"\"'" rangeOfString:[inside substringToIndex:1]].length && [inside hasSuffix:[inside substringToIndex:1]])
        return [self _finchIndex:[inside substringWithRange:NSMakeRange(1, inside.length - 2)]];
    NSInteger index;
    NSScanner *scanner = [NSScanner scannerWithString:inside];
    return [scanner scanInteger:&index] && scanner.atEnd && index >= 0 ? (NSUInteger)index : NSNotFound;
}
- (id)valueForUndefinedKey:(NSString *)key
{
    return [key hasPrefix:@"weights["] ? @([self weightForTargetAtIndex:[self _finchIndexInKey:key]]) : [super valueForUndefinedKey:key];
}
- (void)setValue:(id)value forUndefinedKey:(NSString *)key
{
    if ([key hasPrefix:@"weights["]) [self setWeight:[value doubleValue] forTargetAtIndex:[self _finchIndexInKey:key]];
    else [super setValue:value forUndefinedKey:key];
}
/* A name may have a dot in it, so a path isn't always one. */
- (id)valueForKeyPath:(NSString *)path { return [path hasPrefix:@"weights["] ? [self valueForUndefinedKey:path] : [super valueForKeyPath:path]; }
- (void)setValue:(id)value forKeyPath:(NSString *)path
{
    if ([path hasPrefix:@"weights["]) [self setValue:value forUndefinedKey:path];
    else [super setValue:value forKeyPath:path];
}

- (id)copyWithZone:(NSZone *)zone
{
    SCNMorpher *m = [SCNMorpher new];
    m->_targets = _targets;
    m->_weights = [_weights mutableCopy];
    m->_calculationMode = _calculationMode;
    m->_unifiesNormals = _unifiesNormals;
    return m;
}
- (NSString *)description { return [NSString stringWithFormat:@"<%@ %p>", self.class, self]; }
+ (BOOL)supportsSecureCoding { return YES; }
- (void)encodeWithCoder:(NSCoder *)c
{
    [c encodeObject:_targets forKey:@"targets"];
    if (_weights.count) [c encodeObject:self.weights forKey:@"weights"];
    [c encodeInteger:_calculationMode forKey:@"calculationMode"];
    [c encodeBool:!_unifiesNormals forKey:@"shouldMorphNormals"];
    [c encodeBool:NO forKey:@"useSparseTargets"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
    if (!(self = [self init])) return nil;
    NSArray *targets = [c decodeObjectOfClasses:[NSSet setWithObjects:NSArray.class, SCNGeometry.class, nil] forKey:@"targets"];
    NSArray *weights = [c decodeObjectOfClasses:[NSSet setWithObjects:NSArray.class, NSNumber.class, nil] forKey:@"weights"];
    if ([targets isKindOfClass:NSArray.class]) {
        for (id each in targets) if (![each isKindOfClass:SCNGeometry.class]) return nil;
        self.targets = targets;
    }
    if ([weights isKindOfClass:NSArray.class]) {
        for (id each in weights) if (![each isKindOfClass:NSNumber.class]) return nil;
        self.weights = weights;
    }
    _calculationMode = [c decodeIntegerForKey:@"calculationMode"];
    if ([c containsValueForKey:@"shouldMorphNormals"]) _unifiesNormals = ![c decodeBoolForKey:@"shouldMorphNormals"];
    return self;
}
@end

#pragma mark - Skinners

@implementation SCNSkinner {
    SCNMatrix4 _bind;
    __weak SCNNode *_skeleton;
}
@synthesize baseGeometry = _baseGeometry, bones = _bones, boneInverseBindTransforms = _inverses, boneWeights = _boneWeights, boneIndices = _boneIndices;

/* All of it has to fit together, since the renderer follows the indices; without that there is no skinner. */
static BOOL Fits(SCNGeometry *geometry, NSArray *bones, NSArray *inverses, SCNGeometrySource *weights, SCNGeometrySource *indices)
{
    if (!geometry || !bones.count || inverses.count < bones.count || !weights || !indices) return NO;
    if (weights.vectorCount != indices.vectorCount || weights.componentsPerVector != indices.componentsPerVector) return NO;
    for (id each in bones) if (![each isKindOfClass:SCNNode.class]) return NO;
    for (id each in inverses) if (![each isKindOfClass:NSValue.class] || strcmp([each objCType], @encode(SCNMatrix4))) return NO;
    return YES;
}
+ (instancetype)skinnerWithBaseGeometry:(SCNGeometry *)geometry bones:(NSArray<SCNNode *> *)bones boneInverseBindTransforms:(NSArray<NSValue *> *)inverses
                            boneWeights:(SCNGeometrySource *)weights boneIndices:(SCNGeometrySource *)indices
{
    if (!Fits(geometry, bones, inverses, weights, indices)) return nil;
    SCNSkinner *s = [self new];
    s->_baseGeometry = geometry;
    s->_bones = [bones copy];
    s->_inverses = [inverses copy];
    s->_boneWeights = weights;
    s->_boneIndices = indices;
    /* the skeleton is the bone that all the others hang from */
    for (SCNNode *bone in bones) {
        BOOL all = YES;
        for (SCNNode *other in bones) {
            SCNNode *n = other;
            while (n && n != bone) n = n.parentNode;
            if (!n) { all = NO; break; }
        }
        if (all) { s->_skeleton = bone; break; }
    }
    return s;
}
- (instancetype)init
{
    if ((self = [super init])) _bind = SCNMatrix4Identity;
    return self;
}
- (void)setBaseGeometry:(SCNGeometry *)geometry { if (geometry) _baseGeometry = geometry; }
- (SCNMatrix4)baseGeometryBindTransform { return _bind; }
- (void)setBaseGeometryBindTransform:(SCNMatrix4)bind { _bind = bind; }
- (SCNNode *)skeleton { return _skeleton; }
- (void)setSkeleton:(SCNNode *)skeleton { _skeleton = skeleton; }

- (id)copyWithZone:(NSZone *)zone
{
    SCNSkinner *s = [SCNSkinner new];
    s->_baseGeometry = _baseGeometry;
    s->_bones = _bones;
    s->_inverses = _inverses;
    s->_boneWeights = _boneWeights;
    s->_boneIndices = _boneIndices;
    s->_bind = _bind;
    s->_skeleton = _skeleton;
    return s;
}

static void EncodeMatrix(NSCoder *c, NSString *key, SCNMatrix4 m)
{
    const CGFloat *from = &m.m11;
    float values[16];
    for (int i = 0; i < 16; i++) values[i] = (float)from[i];
    FSCNEncodeFloats(c, key, values, 16);
}
static BOOL DecodeMatrix(NSCoder *c, NSString *key, SCNMatrix4 *m)
{
    float values[16];
    if (!FSCNDecodeFloats(c, key, values, 16)) return NO;
    CGFloat *to = &m->m11;
    for (int i = 0; i < 16; i++) to[i] = values[i];
    return YES;
}
+ (BOOL)supportsSecureCoding { return YES; }
- (void)encodeWithCoder:(NSCoder *)c
{
    [c encodeObject:_baseGeometry forKey:@"baseGeometry"];
    EncodeMatrix(c, @"baseGeometryBindTransform", _bind);
    [_inverses enumerateObjectsUsingBlock:^(NSValue *v, NSUInteger i, BOOL *stop) {
        EncodeMatrix(c, [NSString stringWithFormat:@"baseGeometryBindTransform-%lu", (unsigned long)i], v.SCNMatrix4Value);
    }];
    [c encodeObject:_boneWeights forKey:@"boneWeights"];
    [c encodeObject:_boneIndices forKey:@"boneIndices"];
    [c encodeObject:_bones forKey:@"bones"];
    if (_skeleton) [c encodeObject:_skeleton forKey:@"skeleton"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
    if (!(self = [self init])) return nil;
    _baseGeometry = [c decodeObjectOfClass:SCNGeometry.class forKey:@"baseGeometry"];
    DecodeMatrix(c, @"baseGeometryBindTransform", &_bind);
    _boneWeights = [c decodeObjectOfClass:SCNGeometrySource.class forKey:@"boneWeights"];
    _boneIndices = [c decodeObjectOfClass:SCNGeometrySource.class forKey:@"boneIndices"];
    _bones = [c decodeObjectOfClasses:[NSSet setWithObjects:NSArray.class, SCNNode.class, nil] forKey:@"bones"];
    if (![_bones isKindOfClass:NSArray.class]) return nil;
    NSMutableArray *inverses = [NSMutableArray new];
    for (NSUInteger i = 0; i < _bones.count; i++) {
        SCNMatrix4 m;
        if (!DecodeMatrix(c, [NSString stringWithFormat:@"baseGeometryBindTransform-%lu", (unsigned long)i], &m)) return nil;
        [inverses addObject:[NSValue valueWithSCNMatrix4:m]];
    }
    _inverses = inverses;
    _skeleton = [c decodeObjectOfClass:SCNNode.class forKey:@"skeleton"];
    return Fits(_baseGeometry, _bones, _inverses, _boneWeights, _boneIndices) ? self : nil;
}
@end

#pragma mark - One geometry out of many nodes

/* What the elements with one material are joined into. */
static void Gather(SCNNode *node, simd_float4x4 to, FSCNMesh *mesh, NSMutableArray<SCNMaterial *> *materials, NSMutableArray<NSMutableData *> *indices)
{
    SCNGeometry *g = node.geometry;
    SCNGeometrySource *positions = [g geometrySourcesForSemantic:SCNGeometrySourceSemanticVertex].firstObject;
    if (g && positions) {
        SCNGeometrySource *normals = [g geometrySourcesForSemantic:SCNGeometrySourceSemanticNormal].firstObject;
        SCNGeometrySource *places = [g geometrySourcesForSemantic:SCNGeometrySourceSemanticTexcoord].firstObject;
        uint32_t first = (uint32_t)(mesh->vertices.length / sizeof(FSCNVertex)), count = 0;
        simd_float3x3 turn = simd_matrix(to.columns[0].xyz, to.columns[1].xyz, to.columns[2].xyz);
        turn = simd_transpose(simd_inverse(turn));
        simd_float4 p, n, t;
        for (NSInteger i = 0; i < positions.vectorCount && FSCNSourceVector(positions, i, &p); i++, count++) {
            if (!normals || !FSCNSourceVector(normals, i, &n)) n = simd_make_float4(0, 0, 0, 0);
            if (!places || !FSCNSourceVector(places, i, &t)) t = simd_make_float4(0, 0, 0, 0);
            simd_float3 normal = simd_mul(turn, n.xyz);
            if (simd_length_squared(normal) > 0) normal = simd_normalize(normal);
            p.w = 1;
            [mesh add:simd_mul(to, p).xyz normal:normal u:t.x v:t.y];
        }
        NSArray *own = g.materials;
        [g.geometryElements enumerateObjectsUsingBlock:^(SCNGeometryElement *e, NSUInteger at, BOOL *stop) {
            if (e.primitiveType != SCNGeometryPrimitiveTypeTriangles || !own.count) return;
            SCNMaterial *material = own[at % own.count];
            NSUInteger slot = [materials indexOfObjectIdenticalTo:material];
            if (slot == NSNotFound) {
                slot = materials.count;
                [materials addObject:material];
                [indices addObject:[NSMutableData new]];
            }
            for (NSInteger i = 0; i < e.primitiveCount; i++) {
                uint32_t corners[3];
                for (int k = 0; k < 3; k++) {
                    int64_t v = FSCNElementIndex(e, i * 3 + k);
                    if (v < 0 || v >= count) return;
                    corners[k] = first + (uint32_t)v;
                }
                [indices[slot] appendBytes:corners length:sizeof corners];
            }
        }];
    }
    for (SCNNode *child in node.childNodes) Gather(child, simd_mul(to, child.simdTransform), mesh, materials, indices);
}

SCNNode *FSCNFlatten(SCNNode *node)
{
    SCNNode *clone = [node copy];
    FSCNMesh *mesh = [FSCNMesh new];
    NSMutableArray<SCNMaterial *> *materials = [NSMutableArray new];
    NSMutableArray<NSMutableData *> *indices = [NSMutableArray new];
    Gather(node, matrix_identity_float4x4, mesh, materials, indices);
    for (NSMutableData *each in indices) {
        mesh->indices = each;
        [mesh endElement];
    }
    SCNGeometry *g = [SCNGeometry geometryWithSources:[mesh sources] elements:mesh->elements];
    if (materials.count) g.materials = materials;
    clone.geometry = g;
    return clone;
}
