/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* SceneKit: geometries, and the sources and elements they're made of. */
#import "SCN_Finch.h"
#import <Metal/Metal.h>

SCNGeometrySourceSemantic const SCNGeometrySourceSemanticVertex = @"kGeometrySourceSemanticVertex";
SCNGeometrySourceSemantic const SCNGeometrySourceSemanticNormal = @"kGeometrySourceSemanticNormal";
SCNGeometrySourceSemantic const SCNGeometrySourceSemanticColor = @"kGeometrySourceSemanticColor";
SCNGeometrySourceSemantic const SCNGeometrySourceSemanticTexcoord = @"kGeometrySourceSemanticTexcoord";
SCNGeometrySourceSemantic const SCNGeometrySourceSemanticTangent = @"kGeometrySourceSemanticTangent";
SCNGeometrySourceSemantic const SCNGeometrySourceSemanticVertexCrease = @"kGeometrySourceSemanticVertexCrease";
SCNGeometrySourceSemantic const SCNGeometrySourceSemanticEdgeCrease = @"kGeometrySourceSemanticEdgeCrease";
SCNGeometrySourceSemantic const SCNGeometrySourceSemanticBoneWeights = @"kGeometrySourceSemanticBoneWeights";
SCNGeometrySourceSemantic const SCNGeometrySourceSemanticBoneIndices = @"kGeometrySourceSemanticBoneIndices";

/* The order in which a geometry gives its sources. */
static NSArray<NSString *> *Semantics(void)
{
    return @[ SCNGeometrySourceSemanticVertex, SCNGeometrySourceSemanticNormal, SCNGeometrySourceSemanticTangent, SCNGeometrySourceSemanticColor,
              SCNGeometrySourceSemanticTexcoord, SCNGeometrySourceSemanticVertexCrease, SCNGeometrySourceSemanticEdgeCrease,
              SCNGeometrySourceSemanticBoneWeights, SCNGeometrySourceSemanticBoneIndices ];
}

#pragma mark - Sources

@implementation SCNGeometrySource {
    NSData *_data;
    id<MTLBuffer> _buffer;
    MTLVertexFormat _format;
}
@synthesize semantic = _semantic, vectorCount = _vectorCount, floatComponents = _floatComponents, componentsPerVector = _componentsPerVector;
@synthesize bytesPerComponent = _bytesPerComponent, dataOffset = _dataOffset, dataStride = _dataStride;

+ (instancetype)geometrySourceWithData:(NSData *)data semantic:(SCNGeometrySourceSemantic)semantic vectorCount:(NSInteger)count
                       floatComponents:(BOOL)floats componentsPerVector:(NSInteger)components bytesPerComponent:(NSInteger)bytes
                            dataOffset:(NSInteger)offset dataStride:(NSInteger)stride
{
    SCNGeometrySource *s = [self new];
    s->_data = [data copy] ?: [NSData data];
    s->_semantic = [semantic copy];
    s->_vectorCount = count;
    s->_floatComponents = floats;
    s->_componentsPerVector = components;
    s->_bytesPerComponent = (floats && (bytes == 2 || bytes == 4 || bytes == 8)) || (!floats && (bytes == 1 || bytes == 2 || bytes == 4)) ? bytes : 0;
    s->_dataOffset = offset;
    s->_dataStride = stride ?: components * bytes;
    return s;
}
+ (instancetype)_finchVectors:(const CGFloat *)values count:(NSInteger)count components:(NSInteger)components semantic:(NSString *)semantic
{
    if (count < 0 || (count && !values)) return nil;
    NSMutableData *data = [NSMutableData dataWithLength:(NSUInteger)(count * components) * sizeof(float)];
    float *to = data.mutableBytes;
    for (NSInteger i = 0; i < count * components; i++) to[i] = (float)values[i];
    return [self geometrySourceWithData:data semantic:semantic vectorCount:count floatComponents:YES componentsPerVector:components
                      bytesPerComponent:sizeof(float) dataOffset:0 dataStride:components * (NSInteger)sizeof(float)];
}
+ (instancetype)geometrySourceWithVertices:(const SCNVector3 *)v count:(NSInteger)count
{
    return [self _finchVectors:(const CGFloat *)v count:count components:3 semantic:SCNGeometrySourceSemanticVertex];
}
+ (instancetype)geometrySourceWithNormals:(const SCNVector3 *)v count:(NSInteger)count
{
    return [self _finchVectors:(const CGFloat *)v count:count components:3 semantic:SCNGeometrySourceSemanticNormal];
}
+ (instancetype)geometrySourceWithTextureCoordinates:(const CGPoint *)v count:(NSInteger)count
{
    return [self _finchVectors:(const CGFloat *)v count:count components:2 semantic:SCNGeometrySourceSemanticTexcoord];
}

/* A vertex format's components: how many, their size, whether they're floats. NO for the packed ones. */
static BOOL FormatParts(MTLVertexFormat f, NSInteger *components, NSInteger *bytes, BOOL *floats)
{
    *floats = NO;
    if (f >= MTLVertexFormatUChar2 && f <= MTLVertexFormatChar4Normalized) { *bytes = 1; *components = 2 + (f - MTLVertexFormatUChar2) % 3; return YES; }
    if (f >= MTLVertexFormatUShort2 && f <= MTLVertexFormatShort4Normalized) { *bytes = 2; *components = 2 + (f - MTLVertexFormatUShort2) % 3; return YES; }
    if (f >= MTLVertexFormatHalf2 && f <= MTLVertexFormatHalf4) { *floats = YES; *bytes = 2; *components = 2 + f - MTLVertexFormatHalf2; return YES; }
    if (f >= MTLVertexFormatFloat && f <= MTLVertexFormatFloat4) { *floats = YES; *bytes = 4; *components = 1 + f - MTLVertexFormatFloat; return YES; }
    if (f >= MTLVertexFormatInt && f <= MTLVertexFormatUInt4) { *bytes = 4; *components = 1 + (f - MTLVertexFormatInt) % 4; return YES; }
    if (f == MTLVertexFormatHalf) { *floats = YES; *bytes = 2; *components = 1; return YES; }
    return NO;
}
+ (instancetype)geometrySourceWithBuffer:(id<MTLBuffer>)buffer vertexFormat:(MTLVertexFormat)format semantic:(SCNGeometrySourceSemantic)semantic
                             vertexCount:(NSInteger)count dataOffset:(NSInteger)offset dataStride:(NSInteger)stride
{
    NSInteger components, bytes;
    BOOL floats;
    if (!buffer || !FormatParts(format, &components, &bytes, &floats)) return nil;
    SCNGeometrySource *s = [self geometrySourceWithData:[NSData data] semantic:semantic vectorCount:count floatComponents:floats
                                    componentsPerVector:components bytesPerComponent:bytes dataOffset:offset dataStride:stride];
    s->_buffer = buffer;
    s->_format = format;
    return s;
}
/* A buffer's contents as they are now: the app may change them between frames. */
- (NSData *)data { return _buffer && _buffer.contents ? [NSData dataWithBytes:_buffer.contents length:_buffer.length] : _data; }

BOOL FSCNSourceVector(SCNGeometrySource *s, NSInteger index, simd_float4 *value)
{
    const uint8_t *bytes = s->_buffer ? s->_buffer.contents : s->_data.bytes;
    NSInteger length = (NSInteger)(s->_buffer ? s->_buffer.length : s->_data.length);
    NSInteger size = s->_bytesPerComponent, count = MIN(s->_componentsPerVector, 4), at, end;
    if (!bytes || index < 0 || index >= s->_vectorCount || size <= 0 || count <= 0 || s->_dataStride < 0 || s->_dataOffset < 0) return NO;
    if (__builtin_mul_overflow(index, s->_dataStride, &at) || __builtin_add_overflow(at, s->_dataOffset, &at)) return NO;
    if (__builtin_add_overflow(at, size * count, &end) || end > length) return NO;
    simd_float4 v = { 0, 0, 0, 1 };
    bytes += at;
    for (NSInteger i = 0; i < count; i++, bytes += size) {
        if (s->_floatComponents) {
            if (size == 2) { __fp16 h; memcpy(&h, bytes, 2); v[i] = (float)h; }
            else if (size == 8) { double d; memcpy(&d, bytes, 8); v[i] = (float)d; }
            else { float f; memcpy(&f, bytes, 4); v[i] = f; }
        } else if (size == 1) v[i] = *bytes;
        else if (size == 2) { uint16_t u; memcpy(&u, bytes, 2); v[i] = u; }
        else { uint32_t u; memcpy(&u, bytes, 4); v[i] = u; }
    }
    *value = v;
    return YES;
}

- (NSString *)description
{
    const char *type = "none";
    if (_floatComponents) type = _bytesPerComponent == 4 ? "float" : _bytesPerComponent == 2 ? "half" : _bytesPerComponent == 8 ? "double" : "none";
    else type = _bytesPerComponent == 1 ? "char" : _bytesPerComponent == 2 ? "short" : _bytesPerComponent == 4 ? "int" : "none";
    return [NSString stringWithFormat:@"<%@: %p | semantic=%@ vectors=%ld %sx%ld>", self.class, self, _semantic, (long)_vectorCount, type, (long)_componentsPerVector];
}

+ (BOOL)supportsSecureCoding { return YES; }
- (void)encodeWithCoder:(NSCoder *)c
{
    [c encodeObject:self.data forKey:@"data"];
    [c encodeObject:_semantic forKey:@"semantic"];
    [c encodeInteger:0 forKey:@"mkSemantic"];
    [c encodeInteger:_vectorCount forKey:@"vectorCount"];
    [c encodeBool:_floatComponents forKey:@"floatComponents"];
    [c encodeInteger:_componentsPerVector forKey:@"componentsPerVector"];
    [c encodeInteger:_bytesPerComponent forKey:@"bytesPerComponent"];
    [c encodeInteger:_dataOffset forKey:@"dataOffset"];
    [c encodeInteger:_dataStride forKey:@"dataStride"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
    if (!(self = [super init])) return nil;
    _data = [c decodeObjectOfClass:NSData.class forKey:@"data"] ?: [NSData data];
    _semantic = [c decodeObjectOfClass:NSString.class forKey:@"semantic"];
    _vectorCount = [c decodeIntegerForKey:@"vectorCount"];
    _floatComponents = [c decodeBoolForKey:@"floatComponents"];
    _componentsPerVector = [c decodeIntegerForKey:@"componentsPerVector"];
    _bytesPerComponent = [c decodeIntegerForKey:@"bytesPerComponent"];
    if (_bytesPerComponent != 1 && _bytesPerComponent != 2 && _bytesPerComponent != 4 && _bytesPerComponent != 8) _bytesPerComponent = 0;
    _dataOffset = [c decodeIntegerForKey:@"dataOffset"];
    _dataStride = [c decodeIntegerForKey:@"dataStride"];
    return self;
}
@end

#pragma mark - Elements

@implementation SCNGeometryElement {
    NSData *_data;
    id<MTLBuffer> _buffer;
}
@synthesize primitiveType = _primitiveType, primitiveCount = _primitiveCount, interleavedIndicesChannels = _interleavedIndicesChannels;
@synthesize indicesChannelCount = _indicesChannelCount, bytesPerIndex = _bytesPerIndex, primitiveRange = _primitiveRange, pointSize = _pointSize;
@synthesize minimumPointScreenSpaceRadius = _minimumPointScreenSpaceRadius, maximumPointScreenSpaceRadius = _maximumPointScreenSpaceRadius;

+ (instancetype)geometryElementWithData:(NSData *)data primitiveType:(SCNGeometryPrimitiveType)type primitiveCount:(NSInteger)count
                    indicesChannelCount:(NSInteger)channels interleavedIndicesChannels:(BOOL)interleaved bytesPerIndex:(NSInteger)bytes
{
    /* a polygon's corners are counted in its data, which must be there */
    if (type == SCNGeometryPrimitiveTypePolygon && (count < 0 || (NSInteger)(data.length / (NSUInteger)MAX(bytes, 1)) <= count * 3)) return nil;
    SCNGeometryElement *e = [self new];
    e->_data = [data copy];
    e->_primitiveType = type;
    e->_primitiveCount = count;
    e->_indicesChannelCount = channels;
    e->_interleavedIndicesChannels = interleaved;
    e->_bytesPerIndex = bytes;
    e->_primitiveRange = NSMakeRange(NSNotFound, 0);
    return e;
}
+ (instancetype)geometryElementWithData:(NSData *)data primitiveType:(SCNGeometryPrimitiveType)type primitiveCount:(NSInteger)count bytesPerIndex:(NSInteger)bytes
{
    return [self geometryElementWithData:data primitiveType:type primitiveCount:count indicesChannelCount:1 interleavedIndicesChannels:YES bytesPerIndex:bytes];
}
+ (instancetype)geometryElementWithBuffer:(id<MTLBuffer>)buffer primitiveType:(SCNGeometryPrimitiveType)type primitiveCount:(NSInteger)count
                      indicesChannelCount:(NSInteger)channels interleavedIndicesChannels:(BOOL)interleaved bytesPerIndex:(NSInteger)bytes
{
    if (!buffer) return nil;
    SCNGeometryElement *e = [self geometryElementWithData:nil primitiveType:type primitiveCount:count indicesChannelCount:channels
                               interleavedIndicesChannels:interleaved bytesPerIndex:bytes];
    if (e) e->_buffer = buffer;
    return e;
}
+ (instancetype)geometryElementWithBuffer:(id<MTLBuffer>)buffer primitiveType:(SCNGeometryPrimitiveType)type primitiveCount:(NSInteger)count bytesPerIndex:(NSInteger)bytes
{
    return [self geometryElementWithBuffer:buffer primitiveType:type primitiveCount:count indicesChannelCount:1 interleavedIndicesChannels:YES bytesPerIndex:bytes];
}
- (NSData *)data { return _buffer && _buffer.contents ? [NSData dataWithBytes:_buffer.contents length:_buffer.length] : _data; }

int64_t FSCNElementIndex(SCNGeometryElement *e, NSInteger position)
{
    const uint8_t *bytes = e->_buffer ? e->_buffer.contents : e->_data.bytes;
    NSInteger length = (NSInteger)(e->_buffer ? e->_buffer.length : e->_data.length), size = e->_bytesPerIndex;
    if (position < 0) return -1;
    if (!bytes || !length) return position;                 /* no indices: one vertex after the other */
    if ((size != 1 && size != 2 && size != 4) || position >= length / size) return -1;
    bytes += position * size;
    if (size == 1) return *bytes;
    if (size == 2) { uint16_t i; memcpy(&i, bytes, 2); return i; }
    uint32_t i;
    memcpy(&i, bytes, 4);
    return i;
}

- (NSString *)description
{
    static const char *const types[] = { "triangle", "triangle strip", "line", "point", "polygon" };
    const char *type = _primitiveType >= 0 && _primitiveType < 5 ? types[_primitiveType] : "unknown";
    const char *indices = _bytesPerIndex == 1 ? "char" : _bytesPerIndex == 2 ? "short" : _bytesPerIndex == 4 ? "int" : "none";
    return [NSString stringWithFormat:@"<%@: %p | %ld x %s, %ld channels, %s indices>", self.class, self, (long)_primitiveCount, type, (long)_indicesChannelCount, indices];
}

+ (BOOL)supportsSecureCoding { return YES; }
- (void)encodeWithCoder:(NSCoder *)c
{
    [c encodeObject:self.data forKey:@"elementData"];
    [c encodeInteger:_primitiveType forKey:@"primitiveType"];
    [c encodeInteger:_primitiveCount forKey:@"primitiveCount"];
    [c encodeInteger:_bytesPerIndex forKey:@"bytesPerIndex"];
    [c encodeInteger:_indicesChannelCount forKey:@"indicesChannelCount"];
    [c encodeBool:_interleavedIndicesChannels forKey:@"interleavedIndicesChannels"];
    if (_primitiveRange.location != NSNotFound) {
        [c encodeInteger:(NSInteger)_primitiveRange.location forKey:@"primitiveRangeLocation"];
        [c encodeInteger:(NSInteger)_primitiveRange.length forKey:@"primitiveRangeLength"];
    }
    [c encodeDouble:_pointSize forKey:@"ptSize"];
    [c encodeDouble:_minimumPointScreenSpaceRadius forKey:@"minimumPointScreenSpaceRadius"];
    [c encodeDouble:_maximumPointScreenSpaceRadius forKey:@"maximumPointScreenSpaceRadius"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
    if (!(self = [super init])) return nil;
    _data = [c decodeObjectOfClass:NSData.class forKey:@"elementData"];
    _primitiveType = [c decodeIntegerForKey:@"primitiveType"];
    _primitiveCount = [c decodeIntegerForKey:@"primitiveCount"];
    _bytesPerIndex = [c decodeIntegerForKey:@"bytesPerIndex"];
    _indicesChannelCount = [c containsValueForKey:@"indicesChannelCount"] ? [c decodeIntegerForKey:@"indicesChannelCount"] : 1;
    _interleavedIndicesChannels = [c containsValueForKey:@"interleavedIndicesChannels"] ? [c decodeBoolForKey:@"interleavedIndicesChannels"] : YES;
    _primitiveRange = NSMakeRange(NSNotFound, 0);
    if ([c containsValueForKey:@"primitiveRangeLocation"])
        _primitiveRange = NSMakeRange((NSUInteger)[c decodeIntegerForKey:@"primitiveRangeLocation"], (NSUInteger)[c decodeIntegerForKey:@"primitiveRangeLength"]);
    _pointSize = [c decodeDoubleForKey:@"ptSize"];
    _minimumPointScreenSpaceRadius = [c decodeDoubleForKey:@"minimumPointScreenSpaceRadius"];
    _maximumPointScreenSpaceRadius = [c decodeDoubleForKey:@"maximumPointScreenSpaceRadius"];
    return self;
}
@end

#pragma mark - Making a mesh

@implementation FSCNMesh
- (instancetype)init
{
    if ((self = [super init])) {
        vertices = [NSMutableData new];
        elements = [NSMutableArray new];
        indices = [NSMutableData new];
    }
    return self;
}
- (uint32_t)add:(simd_float3)p normal:(simd_float3)n u:(float)u v:(float)v
{
    FSCNVertex vertex = { { p.x, p.y, p.z }, { n.x, n.y, n.z }, { u, v } };
    [vertices appendBytes:&vertex length:sizeof vertex];
    return (uint32_t)(vertices.length / sizeof vertex) - 1;
}
- (void)triangle:(uint32_t)a :(uint32_t)b :(uint32_t)c
{
    uint32_t corners[3] = { a, b, c };
    [indices appendBytes:corners length:sizeof corners];
}
- (void)endElement
{
    NSUInteger count = indices.length / sizeof(uint32_t);
    const uint32_t *from = indices.bytes;
    NSData *data = [indices copy];
    BOOL wide = separate || vertices.length / sizeof(FSCNVertex) > UINT16_MAX;
    if (!wide) {
        NSMutableData *small = [NSMutableData dataWithLength:count * sizeof(uint16_t)];
        uint16_t *to = small.mutableBytes;
        for (NSUInteger i = 0; i < count; i++) to[i] = (uint16_t)from[i];
        data = small;
    }
    SCNGeometryElement *e = [SCNGeometryElement geometryElementWithData:data primitiveType:SCNGeometryPrimitiveTypeTriangles primitiveCount:(NSInteger)count / 3
                                                    indicesChannelCount:1 interleavedIndicesChannels:!plainIndices bytesPerIndex:wide ? 4 : 2];
    e.pointSize = e.minimumPointScreenSpaceRadius = e.maximumPointScreenSpaceRadius = 1;
    [elements addObject:e];
    indices = [NSMutableData new];
}
- (NSArray<SCNGeometrySource *> *)sources
{
    NSInteger count = (NSInteger)(vertices.length / sizeof(FSCNVertex)), stride = sizeof(FSCNVertex);
    NSArray *semantics = @[ SCNGeometrySourceSemanticVertex, SCNGeometrySourceSemanticNormal, SCNGeometrySourceSemanticTexcoord ];
    NSMutableArray *sources = [NSMutableArray new];
    if (!count && !separate) return sources;
    NSData *shared = vertices;
    if (secondUV) {
        NSMutableData *wider = [NSMutableData new];
        for (NSInteger i = 0; i < count; i++) {
            [wider appendBytes:(const char *)vertices.bytes + i * stride length:(NSUInteger)stride];
            [wider appendBytes:(const char *)secondUV.bytes + i * 8 length:8];
        }
        shared = wider;
        stride += 8;
        semantics = [semantics arrayByAddingObject:SCNGeometrySourceSemanticTexcoord];
    }
    for (NSUInteger s = 0; s < semantics.count; s++) {
        NSInteger offset = (NSInteger)s * 12 - (s == 3 ? 4 : 0), components = s < 2 ? 3 : 2, step = stride;
        NSData *data = shared;
        if (separate) {
            NSMutableData *own = [NSMutableData new];
            for (NSInteger i = 0; i < count; i++) [own appendBytes:(const char *)vertices.bytes + i * stride + offset length:(NSUInteger)components * 4];
            data = own;
            offset = 0;
            step = components * 4;
        }
        [sources addObject:[SCNGeometrySource geometrySourceWithData:data semantic:semantics[s] vectorCount:count floatComponents:YES
                                                 componentsPerVector:components bytesPerComponent:4 dataOffset:offset dataStride:step]];
    }
    return sources;
}
@end

#pragma mark - Geometries

@implementation SCNGeometry {
    NSMutableArray<SCNMaterial *> *_materials;
    NSArray<SCNGeometrySource *> *_sources;
    NSArray<SCNGeometryElement *> *_elements;
    NSArray<NSNumber *> *_channels;
    BOOL _shaped;                       /* the mesh is up to date */
    BOOL _hasBox;
    SCNVector3 _boxMin, _boxMax;
    BOOL _measured, _hasExtent;         /* the bounds of the vertices */
    simd_float3 _low, _high, _middle;
    float _radius;
    NSMutableDictionary<NSString *, id> *_attributes;
    SCNShadableHelper *_shadable;
    FSCNAnimations *_animations;
}
FSCN_SHADABLE
FSCN_ANIMATABLE
@synthesize name = _name, levelsOfDetail = _levelsOfDetail, tessellator = _tessellator, subdivisionLevel = _subdivisionLevel;
@synthesize wantsAdaptiveSubdivision = _wantsAdaptiveSubdivision, edgeCreasesElement = _edgeCreasesElement, edgeCreasesSource = _edgeCreasesSource;

+ (instancetype)geometry { return [self new]; }
+ (instancetype)geometryWithSources:(NSArray<SCNGeometrySource *> *)sources elements:(NSArray<SCNGeometryElement *> *)elements
{
    return [self geometryWithSources:sources elements:elements sourceChannels:nil];
}
+ (instancetype)geometryWithSources:(NSArray<SCNGeometrySource *> *)sources elements:(NSArray<SCNGeometryElement *> *)elements sourceChannels:(NSArray<NSNumber *> *)channels
{
    SCNGeometry *g = [SCNGeometry new];
    g->_materials = [NSMutableArray arrayWithObject:[SCNMaterial material]];
    NSMutableArray *ordered = [NSMutableArray new], *orderedChannels = channels ? [NSMutableArray new] : nil;
    NSMutableArray *kinds = [Semantics() mutableCopy];
    for (SCNGeometrySource *s in sources) if (s.semantic && ![kinds containsObject:s.semantic]) [kinds addObject:s.semantic];
    for (NSString *kind in kinds)
        [sources enumerateObjectsUsingBlock:^(SCNGeometrySource *s, NSUInteger i, BOOL *stop) {
            if (![s.semantic isEqual:kind]) return;
            [ordered addObject:s];
            if (i < channels.count) [orderedChannels addObject:channels[i]];
        }];
    g->_sources = ordered;
    g->_elements = [elements copy] ?: @[];
    g->_channels = orderedChannels;
    return g;
}
- (instancetype)init
{
    if ((self = [super init])) {
        _materials = [NSMutableArray new];
        _wantsAdaptiveSubdivision = YES;
        if (self.class != SCNGeometry.class && [self.class _finchPrefix]) [_materials addObject:[SCNMaterial material]];
    }
    return self;
}
+ (NSString *)_finchPrefix { return nil; }
+ (NSArray<NSString *> *)_finchCounts { return @[]; }
+ (NSArray<NSString *> *)_finchNumbers { return @[]; }
- (FSCNMesh *)_finchMesh { return nil; }
- (BOOL)_finchLow:(simd_float3 *)low high:(simd_float3 *)high radius:(float *)radius { return NO; }
- (void)_finchReshape { _shaped = _measured = NO; }
- (void)_finchShape
{
    if (_shaped) return;
    _shaped = YES;
    FSCNMesh *mesh = [self _finchMesh];
    if (!mesh) return;
    _sources = [mesh sources];
    _elements = [mesh->elements copy];
}

- (NSArray<SCNGeometrySource *> *)geometrySources { [self _finchShape]; return _sources ?: @[]; }
- (NSArray<SCNGeometrySource *> *)geometrySourcesForSemantic:(SCNGeometrySourceSemantic)semantic
{
    NSMutableArray *found = [NSMutableArray new];
    for (SCNGeometrySource *s in self.geometrySources) if ([s.semantic isEqual:semantic]) [found addObject:s];
    return found;
}
- (NSArray<SCNGeometryElement *> *)geometryElements { [self _finchShape]; return _elements ?: @[]; }
- (NSInteger)geometryElementCount { return (NSInteger)self.geometryElements.count; }
- (SCNGeometryElement *)geometryElementAtIndex:(NSInteger)index {
    NSArray *elements = self.geometryElements;
    return index >= 0 && (NSUInteger)index < elements.count ? elements[(NSUInteger)index] : nil;
}
- (NSArray<NSNumber *> *)geometrySourceChannels { return _channels; }

- (NSArray<SCNMaterial *> *)materials { return [_materials copy]; }
- (void)setMaterials:(NSArray<SCNMaterial *> *)materials { _materials = [NSMutableArray arrayWithArray:materials ?: @[]]; }
- (SCNMaterial *)firstMaterial { return _materials.firstObject; }
- (void)setFirstMaterial:(SCNMaterial *)m
{
    if (_materials.count) [_materials removeObjectAtIndex:0];
    if (m) [_materials insertObject:m atIndex:0];
}
- (void)insertMaterial:(SCNMaterial *)m atIndex:(NSUInteger)i { [_materials insertObject:m atIndex:i]; }
- (void)removeMaterialAtIndex:(NSUInteger)i { [_materials removeObjectAtIndex:i]; }
- (void)replaceMaterialAtIndex:(NSUInteger)i withMaterial:(SCNMaterial *)m { [_materials replaceObjectAtIndex:i withObject:m]; }
- (SCNMaterial *)materialWithName:(NSString *)name
{
    for (SCNMaterial *m in _materials) if ([m.name isEqualToString:name]) return m;
    return nil;
}

#pragma mark Bounds

- (void)_finchMeasure
{
    if (_measured) return;
    _measured = YES;
    _hasExtent = [self _finchLow:&_low high:&_high radius:&_radius];
    if (_hasExtent) {
        _middle = (_low + _high) / 2;
        return;
    }
    _low = simd_make_float3(INFINITY, INFINITY, INFINITY);
    _high = -_low;
    SCNGeometrySource *source = [self geometrySourcesForSemantic:SCNGeometrySourceSemanticVertex].firstObject;
    simd_float4 p;
    for (NSInteger i = 0; i < source.vectorCount && FSCNSourceVector(source, i, &p); i++) {
        _low = simd_min(_low, p.xyz);
        _high = simd_max(_high, p.xyz);
        _hasExtent = YES;
    }
    if (!_hasExtent) _low = _high = simd_make_float3(0, 0, 0);
    _middle = (_low + _high) / 2;
    _radius = 0;
    for (NSInteger i = 0; i < source.vectorCount && FSCNSourceVector(source, i, &p); i++) _radius = fmaxf(_radius, simd_distance(p.xyz, _middle));
}
- (BOOL)getBoundingBoxMin:(SCNVector3 *)min max:(SCNVector3 *)max
{
    if (!_hasBox) [self _finchMeasure];
    if (min) *min = _hasBox ? _boxMin : V3(_low);
    if (max) *max = _hasBox ? _boxMax : V3(_high);
    return _hasBox || _hasExtent;
}
- (void)setBoundingBoxMin:(SCNVector3 *)min max:(SCNVector3 *)max
{
    _hasBox = min && max;
    if (!_hasBox) return;
    _boxMin = *min;
    _boxMax = *max;
}
- (BOOL)getBoundingSphereCenter:(SCNVector3 *)center radius:(CGFloat *)radius
{
    [self _finchMeasure];
    if (!_hasExtent) return NO;
    if (center) *center = V3(_middle);
    if (radius) *radius = _radius;
    return YES;
}

- (id)valueForUndefinedKey:(NSString *)key { return _attributes[key]; }
- (void)setValue:(id)value forUndefinedKey:(NSString *)key
{
    FSCNWillChange(self, key);
    if (!_attributes) _attributes = [NSMutableDictionary new];
    _attributes[key] = value;
}

/* The copy has the same materials, sources and elements, not copies of them. */
- (id)copyWithZone:(NSZone *)zone
{
    SCNGeometry *g = [[self.class alloc] init];
    g->_name = _name;
    g->_materials = [_materials mutableCopy];
    g->_sources = _sources;
    g->_elements = _elements;
    g->_channels = _channels;
    g->_hasBox = _hasBox;
    g->_boxMin = _boxMin;
    g->_boxMax = _boxMax;
    g->_levelsOfDetail = _levelsOfDetail;
    g->_tessellator = [_tessellator copy];
    g->_subdivisionLevel = _subdivisionLevel;
    g->_wantsAdaptiveSubdivision = _wantsAdaptiveSubdivision;
    g->_edgeCreasesElement = _edgeCreasesElement;
    g->_edgeCreasesSource = _edgeCreasesSource;
    g->_attributes = [_attributes mutableCopy];
    g->_shadable = [_shadable _finchCopyFor:g];
    g->_shadable.program = nil;     /* macOS's copies don't have it either */
    return [self _finchCopyShape:g];
}
- (instancetype)_finchCopyShape:(SCNGeometry *)to
{
    for (NSString *key in [[self.class _finchNumbers] arrayByAddingObjectsFromArray:[self.class _finchCounts]]) [to setValue:[self valueForKey:key] forKey:key];
    return (id)to;
}

/* The mesh goes with it: it's only made again if one of the numbers that make it moves. */
- (id)_finchShownCopy
{
    [self _finchShape];
    SCNGeometry *g = [self copy];
    g->_shadable = [_shadable _finchCopyFor:g];
    g->_sources = _sources;
    g->_elements = _elements;
    g->_shaped = YES;
    return g;
}
- (void)_finchCollect:(FSCNFrameUpdate *)update paused:(BOOL)paused
{
    for (SCNMaterial *m in _materials) [update collect:m paused:paused];
}
- (void)_finchCompose
{
    for (NSUInteger i = 0; i < _materials.count; i++) {
        SCNMaterial *m = FSCNPresented(_materials[i]);
        if (m == _materials[i]) continue;
        if (!_animations->shown) _animations->shown = [self _finchShownCopy];
        ((SCNGeometry *)_animations->shown)->_materials[i] = m;
    }
}

/* A shape says its numbers. */
- (NSString *)description
{
    NSMutableString *s = [NSMutableString stringWithFormat:@"<%@: %p", self.class, self];
    if (_name) [s appendFormat:@" '%@'", _name];
    NSUInteger elements = self.geometryElements.count;
    if (elements > 1) [s appendFormat:@" | %lu elements", (unsigned long)elements];
    NSArray *numbers = [self.class _finchNumbers];
    if (numbers.count) [s appendString:@" |"];
    for (NSString *key in numbers) if (![key isEqual:@"cornerRadius"]) [s appendFormat:@" %@=%.3f", key, [[self valueForKey:key] doubleValue]];
    [s appendString:@">"];
    return s;
}

#pragma mark Archives

+ (BOOL)supportsSecureCoding { return YES; }
- (void)encodeWithCoder:(NSCoder *)c
{
    if (_name) [c encodeObject:_name forKey:@"name"];
    [c encodeObject:[_materials copy] forKey:@"materials"];
    NSString *prefix = [self.class _finchPrefix];
    if (prefix) {
        for (NSString *key in [self.class _finchNumbers]) [c encodeDouble:[[self valueForKey:key] doubleValue] forKey:[prefix stringByAppendingString:key]];
        for (NSString *key in [self.class _finchCounts]) [c encodeInteger:[[self valueForKey:key] integerValue] forKey:[prefix stringByAppendingString:key]];
        /* what macOS's shapes have besides, and never change */
        if (![self isKindOfClass:SCNFloor.class]) [c encodeInteger:0 forKey:[prefix stringByAppendingString:@"primitiveType"]];
        if ([@[ @"sphere", @"cylinder", @"tube", @"torus" ] containsObject:prefix]) [c encodeDouble:1 forKey:[prefix stringByAppendingString:@"radialSpan"]];
        if ([prefix isEqual:@"sphere"]) [c encodeBool:NO forKey:@"spherehemispheric"];
    } else {
        for (NSString *semantic in Semantics()) {
            NSArray *sources = [self geometrySourcesForSemantic:semantic];
            if (sources.count || [Semantics() indexOfObject:semantic] < 5) [c encodeObject:sources forKey:semantic];
        }
        if (_elements.count) [c encodeObject:_elements forKey:@"elements"];
        if (_channels) [c encodeObject:_channels forKey:@"sourceChannels"];
    }
    [c encodeInteger:(NSInteger)_subdivisionLevel forKey:@"subdivisionLevel"];
    const uint8_t none[4] = { 0 };
    [c encodeBytes:none length:sizeof none forKey:@"subdivisionSettings"];
    [c encodeBool:_wantsAdaptiveSubdivision forKey:@"wantsAdaptiveSubdivision"];
    [c encodeObject:_tessellator forKey:@"tessellator"];
    if (_levelsOfDetail) [c encodeObject:_levelsOfDetail forKey:@"levelsOfDetail"];
    if (_edgeCreasesElement) [c encodeObject:_edgeCreasesElement forKey:@"edgeCreasesElement"];
    if (_edgeCreasesSource) [c encodeObject:_edgeCreasesSource forKey:@"edgeCreasesSource"];
    if (_hasBox) {
        [c encodeObject:[NSValue valueWithSCNVector3:_boxMin] forKey:@"fixedBoundingBoxExtrema[0]"];
        [c encodeObject:[NSValue valueWithSCNVector3:_boxMax] forKey:@"fixedBoundingBoxExtrema[1]"];
    }
    if (_shadable) [c encodeObject:_shadable forKey:@"shadableHelper"];
    if (_attributes.count) [c encodeObject:_attributes forKey:@"valuesForUndefinedKeys"];
}
static NSArray *Objects(NSCoder *c, NSString *key, Class class)
{
    NSArray *a = [c decodeObjectOfClasses:[NSSet setWithObjects:NSArray.class, class, nil] forKey:key];
    if (![a isKindOfClass:NSArray.class]) return nil;
    for (id o in a) if (![o isKindOfClass:class]) return nil;
    return a;
}
- (instancetype)initWithCoder:(NSCoder *)c
{
    if (!(self = [self init])) return nil;
    _name = [c decodeObjectOfClass:NSString.class forKey:@"name"];
    _materials = [NSMutableArray arrayWithArray:Objects(c, @"materials", SCNMaterial.class) ?: @[]];
    NSString *prefix = [self.class _finchPrefix];
    if (prefix) {
        for (NSString *key in [self.class _finchNumbers]) {
            NSString *own = [prefix stringByAppendingString:key];
            if ([c containsValueForKey:own]) [self setValue:@([c decodeDoubleForKey:own]) forKey:key];
        }
        for (NSString *key in [self.class _finchCounts]) {
            NSString *own = [prefix stringByAppendingString:key];
            if ([c containsValueForKey:own]) [self setValue:@([c decodeIntegerForKey:own]) forKey:key];
        }
    } else {
        NSMutableArray *sources = [NSMutableArray new];
        for (NSString *semantic in Semantics()) [sources addObjectsFromArray:Objects(c, semantic, SCNGeometrySource.class) ?: @[]];
        _sources = sources;
        _elements = Objects(c, @"elements", SCNGeometryElement.class);
        _channels = Objects(c, @"sourceChannels", NSNumber.class);
    }
    _subdivisionLevel = (NSUInteger)MAX([c decodeIntegerForKey:@"subdivisionLevel"], 0);
    if ([c containsValueForKey:@"wantsAdaptiveSubdivision"]) _wantsAdaptiveSubdivision = [c decodeBoolForKey:@"wantsAdaptiveSubdivision"];
    _tessellator = [c decodeObjectOfClass:SCNGeometryTessellator.class forKey:@"tessellator"];
    _levelsOfDetail = Objects(c, @"levelsOfDetail", SCNLevelOfDetail.class);
    _edgeCreasesElement = [c decodeObjectOfClass:SCNGeometryElement.class forKey:@"edgeCreasesElement"];
    _edgeCreasesSource = [c decodeObjectOfClass:SCNGeometrySource.class forKey:@"edgeCreasesSource"];
    NSValue *lo = [c decodeObjectOfClass:NSValue.class forKey:@"fixedBoundingBoxExtrema[0]"], *hi = [c decodeObjectOfClass:NSValue.class forKey:@"fixedBoundingBoxExtrema[1]"];
    if (lo && hi) {
        SCNVector3 a = lo.SCNVector3Value, b = hi.SCNVector3Value;
        [self setBoundingBoxMin:&a max:&b];
    }
    _shadable = [c decodeObjectOfClass:SCNShadableHelper.class forKey:@"shadableHelper"];
    NSDictionary *attributes = [c decodeObjectOfClasses:FSCNAttributeClasses() forKey:@"valuesForUndefinedKeys"];
    if ([attributes isKindOfClass:NSDictionary.class]) _attributes = [attributes mutableCopy];
    return self;
}
@end

#pragma mark - Levels of detail, tessellation

@implementation SCNLevelOfDetail {
    BOOL _byRadius;
    CGFloat _threshold;
}
@synthesize geometry = _geometry;
+ (instancetype)_finchLevel:(SCNGeometry *)geometry byRadius:(BOOL)byRadius threshold:(CGFloat)threshold
{
    SCNLevelOfDetail *l = [self new];
    l->_geometry = geometry;
    l->_byRadius = byRadius;
    l->_threshold = threshold;
    return l;
}
+ (instancetype)levelOfDetailWithGeometry:(SCNGeometry *)g screenSpaceRadius:(CGFloat)r { return [self _finchLevel:g byRadius:YES threshold:r]; }
+ (instancetype)levelOfDetailWithGeometry:(SCNGeometry *)g worldSpaceDistance:(CGFloat)d { return [self _finchLevel:g byRadius:NO threshold:d]; }
- (CGFloat)screenSpaceRadius { return _byRadius ? _threshold : 0; }
- (CGFloat)worldSpaceDistance { return _byRadius ? 0 : _threshold; }
- (id)copyWithZone:(NSZone *)zone { return [SCNLevelOfDetail _finchLevel:_geometry byRadius:_byRadius threshold:_threshold]; }
- (NSString *)description
{
    return [NSString stringWithFormat:@"levelOfDetail <%p>: geometry:%@ threshold:%f useDistance:%d", self, _geometry, _threshold, !_byRadius];
}
+ (BOOL)supportsSecureCoding { return YES; }
- (void)encodeWithCoder:(NSCoder *)c
{
    if (_geometry) [c encodeObject:_geometry forKey:@"geometry"];
    [c encodeInteger:_byRadius forKey:@"mode"];
    [c encodeDouble:_threshold forKey:@"threshold"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
    if (!(self = [super init])) return nil;
    _geometry = [c decodeObjectOfClass:SCNGeometry.class forKey:@"geometry"];
    _byRadius = [c decodeIntegerForKey:@"mode"] == 1;
    _threshold = [c decodeDoubleForKey:@"threshold"];
    return self;
}
@end

@implementation SCNGeometryTessellator
@synthesize tessellationFactorScale = _tessellationFactorScale, tessellationPartitionMode = _tessellationPartitionMode, adaptive = _adaptive;
@synthesize screenSpace = _screenSpace, edgeTessellationFactor = _edgeTessellationFactor, insideTessellationFactor = _insideTessellationFactor;
@synthesize maximumEdgeLength = _maximumEdgeLength, smoothingMode = _smoothingMode;
- (instancetype)init
{
    if ((self = [super init])) {
        _tessellationFactorScale = _edgeTessellationFactor = _insideTessellationFactor = _maximumEdgeLength = 1;
        _tessellationPartitionMode = MTLTessellationPartitionModeInteger;
    }
    return self;
}
- (id)copyWithZone:(NSZone *)zone
{
    SCNGeometryTessellator *t = [SCNGeometryTessellator new];
    t->_tessellationFactorScale = _tessellationFactorScale;
    t->_tessellationPartitionMode = _tessellationPartitionMode;
    t->_adaptive = _adaptive;
    t->_screenSpace = _screenSpace;
    t->_edgeTessellationFactor = _edgeTessellationFactor;
    t->_insideTessellationFactor = _insideTessellationFactor;
    t->_maximumEdgeLength = _maximumEdgeLength;
    t->_smoothingMode = _smoothingMode;
    return t;
}
+ (BOOL)supportsSecureCoding { return YES; }
- (void)encodeWithCoder:(NSCoder *)c
{
    [c encodeDouble:_tessellationFactorScale forKey:@"tessellationFactorScale"];
    [c encodeInteger:(NSInteger)_tessellationPartitionMode forKey:@"tessellationPartitionMode"];
    [c encodeBool:_adaptive forKey:@"adaptive"];
    [c encodeBool:_screenSpace forKey:@"screenSpace"];
    [c encodeDouble:_edgeTessellationFactor forKey:@"edgeTessellationFactor"];
    [c encodeDouble:_insideTessellationFactor forKey:@"insideTessellationFactor"];
    [c encodeDouble:_maximumEdgeLength forKey:@"maximumEdgeLength"];
    [c encodeInteger:_smoothingMode forKey:@"smoothingMode"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
    if (!(self = [self init])) return nil;
    _tessellationFactorScale = [c decodeDoubleForKey:@"tessellationFactorScale"];
    _tessellationPartitionMode = (MTLTessellationPartitionMode)[c decodeIntegerForKey:@"tessellationPartitionMode"];
    _adaptive = [c decodeBoolForKey:@"adaptive"];
    _screenSpace = [c decodeBoolForKey:@"screenSpace"];
    _edgeTessellationFactor = [c decodeDoubleForKey:@"edgeTessellationFactor"];
    _insideTessellationFactor = [c decodeDoubleForKey:@"insideTessellationFactor"];
    _maximumEdgeLength = [c decodeDoubleForKey:@"maximumEdgeLength"];
    _smoothingMode = [c decodeIntegerForKey:@"smoothingMode"];
    return self;
}
@end
