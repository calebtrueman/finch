/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* How Finch plays animations, between CALayer, CAAnimation and CATransaction (CAPlay.m). */
#import <QuartzCore/QuartzCore.h>
#import <IOSurface/IOSurfaceRef.h>

#define FINCH_HIDDEN __attribute__((visibility("hidden")))

typedef struct {
    CFTimeInterval beginTime, timeOffset, duration, repeatDuration;
    float speed, repeatCount;
} FinchTiming;

@interface CALayer (FinchPlay)
- (BOOL)_finchCommitted;
- (void)_finchSetCommitted:(BOOL)flag;      /* and its sublayers */
- (void)_finchCommitValues;
- (FinchTiming)_finchTiming:(BOOL)committed;
- (CALayer *)_finchParent;                  /* the model's superlayer, or the layer it masks */
- (NSArray<NSString *> *)_finchAnimationKeys;
- (void)_finchForget:(CAAnimation *)animation key:(NSString *)key;
- (CALayer *)_finchPresentationAt:(CFTimeInterval)time;
- (void)_finchCrossfadeFrom:(id)contents amount:(CGFloat)amount;
- (void)_finchFreezeForTransition:(CATransition *)transition;                        /* keeps what shows now for it */
- (void)_finchTransition:(CATransition *)transition amount:(CGFloat)amount;    /* (a presentation layer is that far in it) */
- (void)_finchChanged;
@end

@interface CAAnimation (FinchPlay)
- (BOOL)_finchBegun;
- (void)_finchSetBegun:(BOOL)flag;
@end

/* Whether a tree is shown somewhere: by a CARenderer, or by who answers this (AppKit). */
extern BOOL (*FinchCALayerIsShown)(CALayer *root);
FINCH_HIDDEN void FinchLayerSetRendered(CALayer *root, BOOL flag);

/* A tree as it shows at a time; AppKit draws windows' layers with it. */
extern void FinchCALayerDraw(CALayer *layer, CGContextRef cg, CFTimeInterval time);

/* A tree that is drawn at times of its own, as a video's: it counts as shown, and none of its animations is over. (The
   tree is kept until then.) */
extern void FinchCALayerSetOffline(CALayer *root, BOOL flag);

/* A layer's own time at an absolute one, and one layer's in another's. */
FINCH_HIDDEN CFTimeInterval FinchLayerTime(CALayer *layer, CFTimeInterval absolute, BOOL committed);
FINCH_HIDDEN CFTimeInterval FinchLayerConvertTime(CFTimeInterval time, CALayer *from, CALayer *to);

/* Applies an animation at its layer's time to a presentation layer. */
FINCH_HIDDEN void FinchAnimationApply(CAAnimation *animation, CFTimeInterval time, CALayer *layer);

/* A layer changed in a way the next commit has to see. */
FINCH_HIDDEN void FinchLayerNeedsCommit(CALayer *layer);
FINCH_HIDDEN void FinchAnimationAdded(CALayer *layer, CAAnimation *animation, NSString *key);
FINCH_HIDDEN void FinchAnimationRemoved(CALayer *layer, CAAnimation *animation);
FINCH_HIDDEN void FinchLayerLock(void);
FINCH_HIDDEN void FinchLayerUnlock(void);
FINCH_HIDDEN void FinchCommit(void);
FINCH_HIDDEN void FinchCommitWhenIdle(void);
FINCH_HIDDEN BOOL FinchIsPlaying(CALayer *root);
FINCH_HIDDEN void FinchLayerWillDraw(CALayer *root);

/* Before an animatable property changes: remembers what shows and runs the key's action. */
FINCH_HIDDEN void FinchLayerWillChange(CALayer *layer, NSString *key);

/* The completion blocks of the open transactions wait for their animations. */
@interface FinchCompletion : NSObject {
@public
    void (^block)(void);
    NSInteger waiting;
    BOOL closed;
}
- (void)enter;
- (void)leave;
- (void)close;
@end
FINCH_HIDDEN NSArray<FinchCompletion *> *FinchOpenCompletions(void);
FINCH_HIDDEN void FinchEnsureTransaction(void);   /* the implicit one, committed by the run loop */
FINCH_HIDDEN BOOL FinchExplicitTransactionOpen(void);
FINCH_HIDDEN void FinchCloseImplicitTransaction(void);
FINCH_HIDDEN unsigned FinchTransactionState(void);  /* +currentState (CAWebKit.m) */
FINCH_HIDDEN extern _Thread_local unsigned FinchCommittingState;   /* that, while a commit goes on; else 0 */

/* Values that show in place of a layer's own (CAWebKit.m). */
FINCH_HIDDEN void FinchLayerApplyModifiers(CALayer *layer, CALayer *presentation);
FINCH_HIDDEN id FinchValueSum(id a, id b);
@interface CALayer (FinchModifiers)
- (void)_finchSetModified:(BOOL)flag;
- (BOOL)inheritsTiming;
@end

/* Layers shown by other processes (CARemote.m). */
FINCH_HIDDEN void FinchContextLayerChanged(CALayer *layer);
FINCH_HIDDEN BOOL FinchContextHasRoot(CALayer *root);          /* a context's layer: it shows */
FINCH_HIDDEN BOOL FinchContextIsUnhosted(CALayer *layer);      /* in a context nobody shows now */
FINCH_HIDDEN void FinchContextsPrepare(void);                  /* before a commit, and then */
FINCH_HIDDEN BOOL FinchContextsExist(void);
FINCH_HIDDEN BOOL FinchContextsCommit(void);                  /* (whether there are contexts) */
FINCH_HIDDEN extern _Thread_local BOOL FinchLayersUnwatched, FinchDrawnMirrored, FinchHostFlipped;
FINCH_HIDDEN CALayer *FinchLayerAsDrawn(CALayer *layer, CFTimeInterval time);
FINCH_HIDDEN void FinchLayerDrawUnder(CALayer *layer, CALayer *parent, CGContextRef cg);
FINCH_HIDDEN CGRect FinchLayerExtentUnder(CALayer *layer, CALayer *parent);
@interface CALayer (FinchRemote)
- (CGFloat)_finchFade:(id *)from;              /* how far a change of contents is, and what it's from */
- (CGColorSpaceRef)_finchUntaggedSpace;        /* the space of surfaces that don't say (NULL: sRGB) */
- (BOOL)contentsOpaque;
- (BOOL)_finchDrawsOutside;
- (CGRect)_finchExtent;                        /* what it draws itself, if outside its bounds */
- (void)_finchSetCopies:(NSArray<NSArray<CALayer *> *> *)copies;
- (void)_finchTransition:(CATransition *)transition from:(CALayer *)before amount:(CGFloat)amount;
- (CATransition *)_finchTransitionFrom:(CALayer **)before amount:(CGFloat *)amount;
- (uint64_t)_finchStamp;
- (void)_finchDrawSublayers:(CGContextRef)cg after:(CFTimeInterval)delay;
- (void)_finchDrawContent:(CGContextRef)cg;
@end

/* Contents that are surfaces (CASurface.m): an IOSurface, or a pixel buffer's; else NULL. */
FINCH_HIDDEN IOSurfaceRef FinchContentsSurface(id contents);
FINCH_HIDDEN CGImageRef FinchSurfaceCreateImage(IOSurfaceRef surface, BOOL opaque, CGColorSpaceRef untagged) CF_RETURNS_RETAINED;

/* A layer's plane in its superlayer's (CAPerspective.m). */
FINCH_HIDDEN BOOL FinchTransformIsFlat(CATransform3D m);                     /* no perspective: affine */
FINCH_HIDDEN CGAffineTransform FinchTransformFlattened(CATransform3D m);
FINCH_HIDDEN BOOL FinchTransformShowsBack(CATransform3D m);
FINCH_HIDDEN CGRect FinchTransformRect(CATransform3D m, CGRect r);
FINCH_HIDDEN void FinchDrawInPerspective(CGContextRef cg, CATransform3D m, CGRect extent, void (^draw)(CGContextRef cg));

/* The part of a path between two fractions of its length. */
FINCH_HIDDEN CGPathRef FinchPathPart(CGPathRef path, double from, double to) CF_RETURNS_RETAINED;

/* Parts of structures by key path (position.x, transform.rotation.z). */
FINCH_HIDDEN id FinchValuePart(id value, NSString *part);
FINCH_HIDDEN id FinchValueBySettingPart(id value, NSString *part, id partValue);
