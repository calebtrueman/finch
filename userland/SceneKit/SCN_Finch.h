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
/* What an archive has for a key, if it is of the class (or a list of them); nil otherwise. */
id FSCNTake(NSCoder *c, Class class, NSString *key);
id FSCNTakeAny(NSCoder *c, NSSet<Class> *classes, NSString *key);
NSArray *FSCNTakeList(NSCoder *c, Class class, NSString *key);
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

/* Constraints at work (SCNSolver.m): the nodes in the order in which they were given theirs, and the node that sees the scene. */
void FSCNSolve(NSArray<SCNNode *> *nodes, SCNNode *eye, double time);
BOOL FSCNActs(SCNConstraint *constraint);
SCNNode *FSCNFirstCamera(SCNNode *root);
@interface SCNConstraint (Solving)
- (void)_finchSolve:(SCNNode *)node eye:(SCNNode *)eye time:(double)time influence:(float)influence;
@end
@interface SCNAccelerationConstraint ()
- (NSMapTable *)_finchMotions;
@end
@interface SCNNode ()
@property(nonatomic, readonly) uint64_t _finchTurn;     /* when it was given its constraints */
- (FSCNTransform)_finchShownTransform;
/* What its file calls it; and the node of that name or of that identifier, itself or below it. */
@property (nonatomic, copy) NSString *_finchIdentifier;
- (SCNNode *)_finchNodeNamed:(NSString *)name;
/* What a constraint makes of it; keep: the next frame starts there. */
- (void)_finchShow:(FSCNTransform)transform keep:(BOOL)keep;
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
NSColor *FSCNExtendedSRGBA(simd_float4 color);

/* Has what this thread changed shown now. */
void FSCNCommitNow(void);

/*
 * Animations. An object that can be animated has an FSCNAnimations once a renderer has seen it or an
 * animation was added. A frame collects these objects, has each animation write its value into a copy of the
 * object's (`shown`), and then puts the copies together. The app's object keeps its own values.
 */
@class FSCNAnimations, FSCNFrameUpdate, FSCNPlaying;
@protocol FSCNAnimated <SCNAnimatable>
- (FSCNAnimations *)_finchAnimations:(BOOL)create;
/* Everything of the object, for values to be written into. */
- (id)_finchShownCopy;
@optional
- (void)_finchCollect:(FSCNFrameUpdate *)update paused:(BOOL)paused;        /* the objects in it that can be animated, too */
- (void)_finchCompose;                                                      /* after they all have their values */
@end
@interface FSCNAnimations : NSObject {
@public
    id shown;               /* what the frame made of the object; nil if that's the object itself */
    BOOL seen;              /* a renderer has it: from now on changes can be animated */
    FSCNFrameUpdate *__unsafe_unretained update;
}
@property(nonatomic, readonly) NSArray<NSString *> *keys;
@property(nonatomic, readonly) BOOL changing;       /* a transaction's changes are on their way */
- (void)add:(SCNAnimationPlayer *)player key:(NSString *)key;
- (void)remove:(NSString *)key over:(double)duration;       /* nil: all */
- (SCNAnimationPlayer *)playerForKey:(NSString *)key;
- (void)copyTo:(FSCNAnimations *)other;
@end
@interface FSCNFrameUpdate : NSObject {
@public
    double time, sceneTime;
    NSMutableArray<SCNNode *> *constrained, *sounding;
}
- (void)add:(id<FSCNAnimated>)object paused:(BOOL)paused;
/* Collects an object with what is in it. */
- (void)collect:(id<FSCNAnimated>)object paused:(BOOL)paused;
- (void)run;
@end
/* A COLLADA file (SCNColladaReader.m); nil for data that isn't one. Each scene is a new one, the entries stay the same. */
@interface FSCNCollada : NSObject
- (instancetype)initWithData:(NSData *)data url:(NSURL *)url options:(NSDictionary *)options;
- (SCNScene *)sceneWithOptions:(NSDictionary *)options;
- (id)propertyForKey:(NSString *)key;
- (NSArray<NSString *> *)identifiersOf:(Class)entries;
- (id)entry:(NSString *)name of:(Class)entries;
- (NSArray *)entriesPassing:(BOOL (NS_NOESCAPE ^)(id entry, NSString *identifier, BOOL *stop))test;
@end
/* Writes one (SCNColladaWriter.m). */
BOOL FSCNWriteCollada(SCNScene *scene, NSURL *url, NSDictionary *options, id<SCNSceneExportDelegate> delegate, SCNSceneExportProgressHandler handler);
/* An object's animations in its archive (SCNAnimationArchive.m). The prefix is what macOS writes before their key paths. */
void FSCNEncodeAnimations(NSCoder *c, id<FSCNAnimated> object, NSString *prefix);
void FSCNDecodeAnimations(NSCoder *c, id<FSCNAnimated> object, NSString *prefix);
typedef enum { FSCNUnknownKind, FSCNFloatKind, FSCNBoolKind, FSCNPartKind, FSCNThreeKind, FSCNOtherKind } FSCNPropertyKind;
/* What a key path from an object leads to: a number, or a part of a vector. */
FSCNPropertyKind FSCNKindOfProperty(id<FSCNAnimated> object, NSString *path);
/* What shows of an object: the object itself, unless something moves in it. */
id FSCNPresented(id<FSCNAnimated> object);
/* Before a property is changed: in a transaction that takes time, the change will. */
void FSCNWillChange(id<FSCNAnimated> object, NSString *key);
/* The transaction's changes begin to move. */
void FSCNBegin(NSArray<FSCNPlaying *> *changes);
/* What this thread changes meanwhile is a frame's doing, which isn't animated again. */
int FSCNQuiet(int depth);        /* the depth that is still quiet; gives the one before, -1 for none */
int FSCNDepth(void);
/* The transaction that is open on this thread; what is animated in it holds its waiter until it has ended. */
BOOL FSCNOpenTransaction(double *duration, CAMediaTimingFunction *__strong *timing, int *depth);
id FSCNWaiter(void);
void FSCNPend(FSCNPlaying *change);
/* The methods of SCNAnimatable, for a class with an instance variable _animations. */
#define FSCN_ANIMATABLE \
    - (FSCNAnimations *)_finchAnimations:(BOOL)create { if (!_animations && create) _animations = [FSCNAnimations new]; return _animations; } \
    FSCN_ANIMATABLE_METHODS
#define FSCN_ANIMATABLE_METHODS \
    - (void)addAnimation:(id<SCNAnimation>)animation forKey:(NSString *)key \
    { \
        SCNAnimation *a = [(id)animation isKindOfClass:CAAnimation.class] ? [SCNAnimation animationWithCAAnimation:(CAAnimation *)animation] : (SCNAnimation *)animation; \
        if (!a) return; \
        SCNAnimationPlayer *p = [SCNAnimationPlayer animationPlayerWithAnimation:a]; \
        p.paused = NO; \
        [self addAnimationPlayer:p forKey:key]; \
    } \
    - (void)addAnimationPlayer:(SCNAnimationPlayer *)player forKey:(NSString *)key { if (player) [[self _finchAnimations:YES] add:player key:key]; } \
    - (void)removeAllAnimations { [[self _finchAnimations:NO] remove:nil over:0]; } \
    - (void)removeAllAnimationsWithBlendOutDuration:(CGFloat)duration { [[self _finchAnimations:NO] remove:nil over:duration]; } \
    - (void)removeAnimationForKey:(NSString *)key { if (key) [[self _finchAnimations:NO] remove:key over:0]; } \
    - (void)removeAnimationForKey:(NSString *)key blendOutDuration:(CGFloat)duration { if (key) [[self _finchAnimations:NO] remove:key over:duration]; } \
    - (void)removeAnimationForKey:(NSString *)key fadeOutDuration:(CGFloat)duration { [self removeAnimationForKey:key blendOutDuration:duration]; } \
    - (NSArray<NSString *> *)animationKeys { return [self _finchAnimations:NO].keys ?: @[]; } \
    - (SCNAnimationPlayer *)animationPlayerForKey:(NSString *)key { return [[self _finchAnimations:NO] playerForKey:key]; } \
    - (CAAnimation *)animationForKey:(NSString *)key { return [[self animationPlayerForKey:key].animation _finchCAAnimation]; } \
    - (void)pauseAnimationForKey:(NSString *)key { [self animationPlayerForKey:key].paused = YES; } \
    - (void)resumeAnimationForKey:(NSString *)key { [self animationPlayerForKey:key].paused = NO; } \
    - (void)setSpeed:(CGFloat)speed forAnimationKey:(NSString *)key { [self animationPlayerForKey:key].speed = speed; } \
    - (BOOL)isAnimationForKeyPaused:(NSString *)key { return [self animationPlayerForKey:key].paused; }

@interface SCNTimingFunction ()
- (CAMediaTimingFunction *)_finchFunction;
@end
@interface SCNAnimationEvent ()
@property(nonatomic, readonly) CGFloat _finchTime;
@property(nonatomic, readonly) SCNAnimationEventBlock _finchBlock;
@end
@interface SCNAnimation ()
@property(nonatomic, readonly) NSUInteger _finchVersion;        /* counts the changes */
- (CAAnimation *)_finchValues;                                  /* the one it was made of */
- (CAAnimation *)_finchCAAnimation;                             /* a new one, with what is set now */
@end
@interface SCNAnimationPlayer ()
- (void)_finchTake:(SCNAnimation *)animation;       /* one that was read has none yet */
@end
@interface SCNAnimationPlayer () <FSCNAnimated> {
@public
    /* where it is */
    BOOL _paused, _begun, _rested, _ended, _leaving;
    double _last, _elapsed, _leaveDuration, _leaveElapsed;
    double _progress;       /* and where it was, for the events */
    long _cycle;
}
@end
@interface SCNNode () <FSCNAnimated>
@end
@interface SCNGeometry () <FSCNAnimated>
@end
@interface SCNMaterial () <FSCNAnimated>
@end
@interface SCNMaterialProperty () <FSCNAnimated>
@end
@interface SCNLight () <FSCNAnimated>
@end
@interface SCNCamera () <FSCNAnimated>
@end
@interface SCNMorpher () <FSCNAnimated>
@end
@interface SCNConstraint () <FSCNAnimated>
@end

/* An action as SCNAction.m runs it: _step: gives when it ended, or infinity. */
@interface SCNAction () {
@public
    double _duration;
    SCNActionTimingMode _timingMode;
    SCNActionTimingFunction _timingFunction;
    double _speed;
    BOOL _begun;
    float _lastRatio;
}
- (void)_restart;
- (void)_begin:(SCNNode *)node;
- (void)_apply:(float)ratio node:(SCNNode *)node;
- (double)_step:(double)time node:(SCNNode *)node;
@end

@interface SCNActionPlaySound : SCNAction { SCNAudioSource *_source; BOOL _wait; SCNAudioPlayer *_player; }
+ (SCNAction *)_play:(SCNAudioSource *)source wait:(BOOL)wait;
@end

/* Sounds (SCNAudio.m). */
@class AVAudioFormat, AVAudioPCMBuffer;
@interface SCNAudioSource ()
@property(nonatomic, readonly) AVAudioFormat *_finchFormat;         /* nil if there is no sound in the file */
@property(nonatomic, readonly) AVAudioPCMBuffer *_finchBuffer;      /* all of it, unless it is streamed */
@property(nonatomic, readonly) NSURL *_finchURL;
@property(nonatomic, readonly) double _finchDuration;
@end
@interface SCNRenderer ()
@property(nonatomic, strong) AVAudioEnvironmentNode *_finchEnvironment;
@property(nonatomic, strong) NSSet<SCNAudioPlayer *> *_finchPlaying;
@end
@interface SCNRenderer (Sounds)
- (void)_finchSound:(NSArray<SCNNode *> *)nodes eye:(SCNNode *)eye;
- (void)_finchSilence;
@end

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
@interface SCNScene ()
/* What the scene itself has that can be animated. */
- (void)_finchCollect:(FSCNFrameUpdate *)update;
@end
