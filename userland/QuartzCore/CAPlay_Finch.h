/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* How Finch plays animations, between CALayer, CAAnimation and CATransaction (CAPlay.m). */
#import <QuartzCore/QuartzCore.h>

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

/* The part of a path between two fractions of its length. */
FINCH_HIDDEN CGPathRef FinchPathPart(CGPathRef path, double from, double to) CF_RETURNS_RETAINED;

/* Parts of structures by key path (position.x, transform.rotation.z). */
FINCH_HIDDEN id FinchValuePart(id value, NSString *part);
FINCH_HIDDEN id FinchValueBySettingPart(id value, NSString *part, id partValue);
