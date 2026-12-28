/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * SceneKit.framework: what its files share. See docs/design/SCENEKIT.md.
 */
#pragma once
#import <SceneKit/SceneKit.h>
#include <simd/simd.h>

/* Vectors and matrices are kept in single precision, as macOS keeps them. */
static inline simd_float3 F3(SCNVector3 v) { return simd_make_float3((float)v.x, (float)v.y, (float)v.z); }
static inline simd_float4 F4(SCNVector4 v) { return simd_make_float4((float)v.x, (float)v.y, (float)v.z, (float)v.w); }
static inline SCNVector3 V3(simd_float3 v) { return (SCNVector3){ v.x, v.y, v.z }; }
static inline SCNVector4 V4(simd_float4 v) { return (SCNVector4){ v.x, v.y, v.z, v.w }; }

/*
 * A node's transform. The rotation is kept the way it was last given, which is also how it is
 * archived. A matrix is kept as it is until a part of the transform is set.
 */
typedef enum { FSCNQuaternion, FSCNEuler, FSCNAxisAngle } FSCNRotationKind;
typedef struct {
    simd_float3 position, scale;
    simd_float4 rotation;       /* by the kind: x y z w; the three angles; the axis and the angle */
    FSCNRotationKind kind;
    BOOL hasMatrix;
    simd_float4x4 matrix;
} FSCNTransform;

extern const FSCNTransform FSCNTransformIdentity;
simd_float4x4 FSCNTransformMatrix(const FSCNTransform *t);
void FSCNTransformSetMatrix(FSCNTransform *t, simd_float4x4 m);
simd_float4 FSCNTransformQuaternion(const FSCNTransform *t);
simd_float3 FSCNTransformEuler(const FSCNTransform *t);
simd_float4 FSCNTransformAxisAngle(const FSCNTransform *t);
/* The rotation of a matrix, whatever its axes' lengths. */
simd_float4 FSCNMatrixQuaternion(simd_float4x4 m);
/* A quaternion's matrix, without making the quaternion one of length 1. */
simd_float3x3 FSCNQuaternionMatrix(simd_float4 q);

/*
 * What shows (the presentation nodes, the renderer) is what the last transaction committed.
 * An object that was changed is told so when the transaction ends.
 */
@protocol FSCNCommitting <NSObject>
- (void)_finchCommit;
@end
void FSCNTouch(id<FSCNCommitting> object);
void FSCNLock(void);
void FSCNUnlock(void);

@interface SCNNode () <FSCNCommitting>
- (simd_float4x4)_finchWorld;
/* The transform with the pivot taken off. */
- (simd_float4x4)_finchLocal;
@end

/* Fixed-size values in archives: NO, and the value left alone, if the size isn't right. */
void FSCNEncodeFloats(NSCoder *c, NSString *key, const float *values, NSUInteger count);
BOOL FSCNDecodeFloats(NSCoder *c, NSString *key, float *values, NSUInteger count);
/* The property-list classes, and the ones that attributes may have besides. */
NSSet<Class> *FSCNAttributeClasses(void);

/*
 * The data of a source is an app's or a file's: every read is checked against its length.
 * Missing components are 0, a missing fourth one is 1. NO if the vector isn't there.
 */
BOOL FSCNSourceVector(SCNGeometrySource *source, NSInteger index, simd_float4 *value);
/* The same for an element's indices, by position in its data; -1 if it isn't there. */
int64_t FSCNElementIndex(SCNGeometryElement *element, NSInteger position);

/* A mesh being made: vertices with the three things all of SceneKit's shapes have. */
typedef struct { float position[3], normal[3], uv[2]; } FSCNVertex;
@interface FSCNMesh : NSObject {
@public
    NSMutableData *vertices;        /* FSCNVertex */
    NSMutableArray<SCNGeometryElement *> *elements;
    NSMutableData *indices;         /* uint32_t, of the element that is being made */
    BOOL separate, plainIndices;    /* a source of its own for each thing; elements that say they aren't interleaved */
    NSData *secondUV;
}
- (uint32_t)add:(simd_float3)position normal:(simd_float3)normal u:(float)u v:(float)v;
- (void)triangle:(uint32_t)a :(uint32_t)b :(uint32_t)c;
- (void)endElement;
- (NSArray<SCNGeometrySource *> *)sources;
@end

@interface SCNGeometry ()
/* What a shape of SceneKit's is made of; nil in a geometry that was given its sources. */
- (FSCNMesh *)_finchMesh;
/* A property that the mesh depends on was changed. */
- (void)_finchReshape;
- (instancetype)_finchCopyShape:(SCNGeometry *)to;
/* The prefix of a shape's archive keys, its properties that are counts and those that are numbers. */
+ (NSString *)_finchPrefix;
+ (NSArray<NSString *> *)_finchCounts;
+ (NSArray<NSString *> *)_finchNumbers;
/* A shape's bounds are its measures', not its vertices': the box, and the sphere's radius around the box's middle. NO to use the vertices. */
- (BOOL)_finchLow:(simd_float3 *)low high:(simd_float3 *)high radius:(float *)radius;
@end

/* What a transform constraint's block is given. */
typedef enum { FSCNWholeTransform, FSCNPosition, FSCNOrientation } FSCNTransformKind;
@interface SCNTransformConstraint ()
@property(nonatomic, readonly) id _finchBlock;
@property(nonatomic, readonly) FSCNTransformKind _finchKind;
@property(nonatomic, readonly) BOOL _finchWorldSpace;
@end

@interface SCNMorpher () <NSCopying>
@end
@interface SCNSkinner () <NSCopying>
@end

/* A copy of a node with the geometry of all that hangs from it. */
SCNNode *FSCNFlatten(SCNNode *node);

/* Archives by a table: the property, its key in the archive if that is another one, and what it is. */
typedef struct { const char *property, *key; char kind; } FSCNField;      /* f a number, i a whole number, b yes or no, s a string */
void FSCNEncodeFields(NSCoder *c, id object, const FSCNField *fields, size_t count);
void FSCNDecodeFields(NSCoder *c, id object, const FSCNField *fields, size_t count);
void FSCNCopyFields(id from, id to, const FSCNField *fields, size_t count);

/* What a material property is for, as archives number it. */
typedef NS_ENUM(NSInteger, FSCNPropertyType) {
    FSCNEmission, FSCNAmbient, FSCNDiffuse, FSCNSpecular, FSCNReflective, FSCNTransparent, FSCNMultiply, FSCNNormal, FSCNAmbientOcclusion,
    FSCNSelfIllumination, FSCNMetalness, FSCNRoughness, FSCNProbeEnvironment = 13 /* and a scene's */, FSCNGobo, FSCNBackground,
    FSCNOwnProperty, FSCNDisplacement, FSCNColorGrading, FSCNClearCoat, FSCNClearCoatRoughness, FSCNClearCoatNormal,
};
@interface SCNMaterialProperty ()
- (instancetype)initFinchFor:(id)parent type:(FSCNPropertyType)type;
- (SCNMaterialProperty *)_finchCopyFor:(id)parent;
@property(nonatomic, readonly) FSCNPropertyType _finchType;
@property(nonatomic, readonly) BOOL _finchIsSet;
@end

/* What the app gave a geometry or a material for the shader. The name is that of macOS's archives. */
@interface SCNShadableHelper : NSObject <NSSecureCoding>
@property(nonatomic, weak) id owner;
@property(nonatomic, copy) NSDictionary<NSString *, NSString *> *shaderModifiers;
@property(nonatomic, strong) SCNProgram *program;
@property(nonatomic, strong) NSNumber *minimumLanguageVersion;
@property(nonatomic, readonly) NSMutableDictionary<NSString *, id> *bindings, *unbindings;
- (SCNShadableHelper *)_finchCopyFor:(id)owner;
@end
/* The methods of SCNShadable, for a class with an instance variable _shadable. */
#define FSCN_SHADABLE \
    - (SCNShadableHelper *)_finchShadable { if (!_shadable) { _shadable = [SCNShadableHelper new]; _shadable.owner = self; } return _shadable; } \
    - (SCNProgram *)program { return _shadable.program; } \
    - (void)setProgram:(SCNProgram *)program { self._finchShadable.program = program; } \
    - (NSDictionary *)shaderModifiers { return _shadable.shaderModifiers; } \
    - (void)setShaderModifiers:(NSDictionary *)modifiers { self._finchShadable.shaderModifiers = modifiers; } \
    - (NSNumber *)minimumLanguageVersion { return _shadable.minimumLanguageVersion; } \
    - (void)setMinimumLanguageVersion:(NSNumber *)version { self._finchShadable.minimumLanguageVersion = version; } \
    - (void)handleBindingOfSymbol:(NSString *)symbol usingBlock:(SCNBindingBlock)block { self._finchShadable.bindings[symbol] = [block copy]; } \
    - (void)handleUnbindingOfSymbol:(NSString *)symbol usingBlock:(SCNBindingBlock)block { self._finchShadable.unbindings[symbol] = [block copy]; }

/* The block that fills a buffer of a program's, and how often. */
@interface SCNProgram ()
- (SCNBufferBindingBlock)_finchBlockForBuffer:(NSString *)name frequency:(SCNBufferFrequency *)frequency;
@end

/* A color as SceneKit takes it: an NSColor, or a CGColor. */
NSColor *FSCNColor(id color);
simd_float4 FSCNColorSRGB(id color);
NSColor *FSCNExtendedSRGB(float r, float g, float b);

/* Has what this thread changed shown now. */
void FSCNCommitNow(void);

/* The actions that run on a node. */
@interface FSCNActions : NSObject
@property(nonatomic, readonly) NSUInteger count;
@property(nonatomic, readonly) NSArray<NSString *> *keys;
- (void)run:(SCNAction *)action key:(NSString *)key completion:(void (^)(void))block;
- (SCNAction *)actionForKey:(NSString *)key;
- (void)removeKey:(NSString *)key;      /* nil: all */
- (void)updateNode:(SCNNode *)node time:(double)time paused:(BOOL)paused;
@end
@interface SCNNode ()
/* A frame of a renderer's: what moves on this node and below it moves to where it is at that time. */
- (void)_finchUpdate:(double)time paused:(BOOL)paused;
@end
