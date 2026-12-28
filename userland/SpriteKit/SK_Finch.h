/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * SpriteKit.framework: what its files share. See docs/design/SPRITEKIT.md.
 */
#pragma once
#import <SpriteKit/SpriteKit.h>
#import <CoreImage/CoreImage.h>
#include <simd/simd.h>

typedef struct { float r, g, b, a; } SKRGBA; /* not premultiplied */

SKRGBA SKRGBAFromColor(NSColor *color);
NSColor *SKColorFromRGBA(SKRGBA c);

/* Points, sizes, rects and paths as macOS's archives of nodes have them: values, and the elements of a path. */
#ifdef __cplusplus
extern "C" {
#endif
CGPoint SKDecodePoint(NSCoder *c, NSString *key, CGPoint otherwise);
CGSize SKDecodeSize(NSCoder *c, NSString *key, CGSize otherwise);
CGRect SKDecodeRect(NSCoder *c, NSString *key, CGRect otherwise);
/* A number, which is an object or not by the key and the version. */
double SKDecodeNumber(NSCoder *c, NSString *key, double otherwise);
/* Four numbers whose keys end in R, G, B and A. */
void SKEncodeRGBA(NSCoder *c, SKRGBA v, NSString *key);
SKRGBA SKDecodeRGBA(NSCoder *c, NSString *key, SKRGBA otherwise);
/* The class that an archived node was given in Xcode's editor, if it is another of that kind. */
Class SKCustomClass(NSCoder *c, Class own);
/* An unarchiver that finds the app's classes. */
NSKeyedUnarchiver *SKReader(NSData *data);
/* What a texture is multiplied by, for a colour mixed in. */
SKRGBA SKMixed(SKRGBA c, float f);
void SKEncodePath(NSCoder *c, CGPathRef path);
CGPathRef SKDecodePath(NSCoder *c) CF_RETURNS_RETAINED;
/* The same with another key, and the points multiplied. */
void SKEncodePathAs(NSCoder *c, NSString *key, CGPathRef path, double scale);
CGPathRef SKDecodePathAs(NSCoder *c, NSString *key, double scale) CF_RETURNS_RETAINED;
#ifdef __cplusplus
}
#endif

/* For descriptions. */
static inline NSString *SKPointText(CGPoint p) { return [NSString stringWithFormat:@"{%g, %g}", p.x, p.y]; }
static inline NSString *SKRectText(CGRect r) { return [NSString stringWithFormat:@"{{%g, %g}, {%g, %g}}", r.origin.x, r.origin.y, r.size.width, r.size.height]; }

/* --- pixels --- */

/* A picture: RGBA, 8 bits, premultiplied, the top row first. */
@interface _SKPixels : NSObject {
@public
	uint8_t *data;
	int width, height; /* in pixels */
}
+ (instancetype)pixelsWithWidth:(int)width height:(int)height;
+ (instancetype)pixelsWithImage:(CGImageRef)image;
- (CGImageRef)copyImage CF_RETURNS_RETAINED;
/* A context that draws in it, with its origin at the lower left corner. */
- (CGContextRef)createContext CF_RETURNS_RETAINED;
@end

/* What textures are of, shared by copies, by parts, and by all the pictures of an atlas's sheet:
 * how it is filtered is a matter of it, and not of the one texture. */
@interface _SKSource : NSObject {
@public
	SKTextureFilteringMode filtering;
	_SKPixels *pixels; /* a sheet, or a picture found by name; otherwise none */
	CGSize size;       /* in points */
	NSString *name;    /* a sheet's file */
}
@end

@interface SKTexture () {
@package
	_SKPixels *_pixels;
	CGSize _size;       /* of the whole picture, in points */
	CGRect _rect;       /* the part of the picture that this is, in units of it */
	NSString *_imageName, *_atlasName, *_label;
	BOOL _isData, _isPart;
	_SKSource *_source;
	BOOL _usesMipmaps;
	/* a picture off a sheet: where it is there, in units of the sheet (empty for other textures) */
	CGRect _shown;
	CGPoint _cropOffset, _cropScale;
	BOOL _turned;
}
+ (instancetype)_missing;
- (NSData *)_copyImageData;
- (instancetype)_initWithPixels:(_SKPixels *)pixels size:(CGSize)size;
- (_SKPixels *)_pixels;
@end

/* A picture of a sprite atlas in the app's asset catalog, and one of the app's .atlasc atlases, by its name alone. */
SKTexture *SKCatalogTexture(NSString *name);
SKTexture *SKPackedTexture(NSString *name);

/* --- warps --- */

/* Both in units of what is warped: a corner of a triangle, and what is seen there. */
typedef struct { vector_float2 from, to; } SKMeshPoint;

@interface SKWarpGeometryGrid ()
- (NSData *)_meshWithLevels:(NSInteger)levels;
- (CGRect)_bounds; /* of where it goes */
- (SKWarpGeometryGrid *)_to:(SKWarpGeometryGrid *)other at:(float)t;
- (BOOL)_fits:(SKWarpGeometryGrid *)other;
@end

/* --- what is drawn --- */

typedef NS_ENUM(int, SKDrawKind) { SKDrawQuad, SKDrawPicture, SKDrawGroup };

@class SKDrawing;

/* One thing to draw. The list is made without knowing who draws it: SKRaster.m does on the
 * CPU; a Metal one would take the same list. */
@interface SKDrawItem : NSObject {
@public
	SKDrawKind kind;
	double z;
	NSUInteger order;
	CGAffineTransform transform; /* quads: the unit square to the drawing's points */
	SKTexture *texture;          /* or none: just the colour */
	CGRect part;                 /* of the texture, in units of it */
	SKRGBA color;                /* the colour, or what the texture is multiplied by */
	SKBlendMode blend;
	float alpha;
	/* pictures: drawn by a node with Core Graphics, in the drawing's points */
	CGRect bounds;
	void (^draw)(CGContextRef context);
	NSData *mesh;                /* triangles (SKMeshPoint) to draw instead of the whole; for groups,
	                              * of the unit square that `transform` puts into the drawing */
	/* groups: drawn on their own, then as one */
	SKDrawing *group, *mask;
	BOOL invertMask;
	CIFilter *filter;
}
@end

@interface SKDrawing : NSObject {
@public
	NSMutableArray<SKDrawItem *> *items;
	double scale; /* pixels in a point of the view, for what nodes draw themselves */
}
- (SKDrawItem *)add:(SKDrawKind)kind z:(double)z;
- (void)addNode:(SKNode *)node transform:(CGAffineTransform)transform alpha:(float)alpha z:(double)z;
/* Sorts by depth; what was added first is lower among equals. */
- (void)sort;
/* Draws on the pixels; the transform takes the drawing's points to pixels, y downwards. */
- (void)renderInto:(_SKPixels *)target transform:(CGAffineTransform)transform;
@end

/* --- nodes --- */

typedef struct { float x, y; } SKVec2;

@interface SKNode () {
@package
	NSMutableArray<SKNode *> *_children;
	SKNode *__unsafe_unretained _parent;
	SKVec2 _position, _scale;
	float _zPosition, _zRotation, _alpha, _speed;
	BOOL _paused, _hidden;
	NSString *_name;
	NSMutableDictionary *_userData;
	NSMutableArray *_running; /* of _SKRunning */
	NSArray<SKConstraint *> *_constraints;
	SKReachConstraints *_reachConstraints;
	double _time; /* of the scene when this was last updated */
	SKPhysicsBody *_physicsBody;
	SKVec2 _bodyScale; /* the node's when it got the body: what the body's shape was made for */
	NSHashTable<SKEmitterNode *> *_emitters; /* whose particles are among this node's children */
}
/* The node, with its branch, is in the scene, or no more: its bodies and fields go with it. */
- (void)_entered:(SKScene *)scene;
- (void)_left:(SKScene *)scene;
/* The sum of the angles, and the product of the scales, up to the scene. */
- (double)_worldAngle;
- (SKVec2)_worldScale;
/* From the node's coordinates to its parent's. */
- (CGAffineTransform)_transform;
- (CGAffineTransform)_worldTransform;
/* What the node itself covers, in its own coordinates; null if nothing. */
- (CGRect)_content;
- (void)_addTo:(SKDrawing *)drawing transform:(CGAffineTransform)transform alpha:(float)alpha z:(double)z;
- (BOOL)_drawsChildren; /* itself, in _addTo:... */
- (void)_update:(double)time speed:(float)speed paused:(BOOL)paused;
- (void)_applyConstraints;
- (void)_moveToScenePoint:(CGPoint)point;
- (void)_copyFrom:(SKNode *)node;
@end

@interface SKSpriteNode () {
@package
	SKRGBA _rgba;
	CGSize _base; /* without the scale */
}
- (void)_setRGBA:(SKRGBA)rgba;
@end

@interface SKScene () {
@package
	SKView *__weak _skView;
	BOOL _resetsTime;
}
- (void)_setView:(SKView *)view;
- (void)_updateAt:(double)time;
/* The scene's own clock at its last frame. */
- (double)_time;
/* From the scene's coordinates to those of a view of a size, y upwards. */
- (CGAffineTransform)_transformToSize:(CGSize)size;
/* Draws the scene, with its background, to fill the pixels. */
- (void)_renderInto:(_SKPixels *)target size:(CGSize)size scale:(double)scale transparent:(BOOL)transparent;
@end

@interface SKConstraint ()
- (void)_applyTo:(SKNode *)node;
@end

/* --- particles --- */

@interface SKKeyframeSequence ()
/* How many numbers there are: 1, 4 for a colour, or 0 for nothing. */
- (int)_sample:(float)time into:(float[4])out;
@end

@interface SKEmitterNode ()
/* The particles, in the coordinates of the node that they are in. */
- (void)_addParticlesTo:(SKDrawing *)drawing transform:(CGAffineTransform)transform alpha:(float)alpha z:(double)z;
@end

/* --- tiles --- */

@interface SKTileDefinition ()
- (SKTexture *)_textureAt:(double)time;
- (CGAffineTransform)_unit;
@end

@interface SKTileGroup ()
- (BOOL)_isPlain;
- (NSArray<SKTileDefinition *> *)_definitionsBeside:(NSUInteger)mask type:(SKTileSetType)type;
@end

@interface SKTileSet ()
- (NSArray<SKTileDefinition *> *)_definitions;
@end

/* --- physics, in SKPhysics.mm: metres inside, 150 points in one --- */

#define SK_POINTS_PER_METRE 150.0f

@interface SKPhysicsWorld ()
- (void)_addBody:(SKPhysicsBody *)body;
- (void)_removeBody:(SKPhysicsBody *)body;
- (void)_addField:(SKFieldNode *)field;
- (NSArray<SKFieldNode *> *)_fields;
- (void)_removeField:(SKFieldNode *)field;
- (void)_setBounce:(float)least; /* metres a second: what is slower stays where it falls; 1 otherwise */
- (void)_step:(double)passed; /* seconds; as many steps of 1/120 as they come to */
@end

@interface SKPhysicsBody () <NSCopying>
@property (nonatomic, readwrite, weak, nullable) SKNode *node;
@end

@interface SKFieldNode ()
/* Where the field is now, for the forces after. */
- (void)_place;
@end

#ifdef __cplusplus
extern "C" {
#endif
/* What the fields do to a body: the force in newtons, its own weight included; an exclusive field
 * is alone, even without the weight. Time is the world's. */
simd_float3 SKFieldsForce(NSArray<SKFieldNode *> *fields, uint32_t mask, simd_float3 at, simd_float3 velocity, float mass, float charge, double time, simd_float3 weight);
/* The velocity that a velocity field gives; NO if none does. */
BOOL SKFieldsVelocity(NSArray<SKFieldNode *> *fields, uint32_t mask, simd_float3 at, simd_float3 *velocity);
#ifdef __cplusplus
}
#endif

/* --- actions --- */

@interface SKAction () {
@package
	double _duration;
	SKActionTimingMode _timingMode;
	SKActionTimingFunction _timingFunction;
	float _speed;
	BOOL _begun;
	float _lastRatio;
}
/* A run: the action is a copy of its own by then. Time is since the start, before the action's speed.
 * Answers when it ended, or infinity. */
- (double)_step:(double)time node:(SKNode *)node;
- (void)_restart;
- (void)_begin:(SKNode *)node;
- (void)_apply:(float)ratio node:(SKNode *)node;
- (float)_ease:(float)ratio;
/* macOS doesn't tell when one of these is done. */
- (BOOL)_endsSilently;
- (NSArray<SKAction *> *)_inner;
@end

@interface _SKRunning : NSObject {
@public
	SKAction *action;
	NSString *key;
	void (^completion)(void);
	double time, last;
	BOOL begun, removed;
}
@end

/* --- transitions --- */

@interface SKTransition () {
@package
	int _kind;
	SKTransitionDirection _direction;
	double _duration;
	SKRGBA _color;
	CIFilter *_filter;
}
- (void)_drawFrom:(SKTexture *)from to:(SKTexture *)to ratio:(double)t in:(_SKPixels *)target;
@end

double SKNow(void); /* seconds, as the views count them */
