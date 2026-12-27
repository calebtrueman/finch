/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Core Animation as WebKit uses it: the state of transactions, also in each phase of a commit; layers that don't
 * inherit their superlayer's time; values that show in place of a layer's (presentation modifiers), in a tree that a
 * context shows. Compared with Apple's.
 */
#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>
#include <dlfcn.h>
#include <pthread.h>

@interface CATransaction (WebKit)
+ (unsigned)currentState;
+ (void)addCommitHandler:(void (^)(void))block forPhase:(int)phase;
@end
@interface CALayer (WebKit)
@property BOOL inheritsTiming;
- (void *)regionBeingDrawn;
- (void)addPresentationModifier:(id)modifier;
- (void)removePresentationModifier:(id)modifier;
@end
@interface CAAnimation (WebKit)
@property unsigned highFrameRateReason;
@end
@interface CAPresentationModifierGroup : NSObject
+ (instancetype)groupWithCapacity:(NSUInteger)capacity;
@property (readonly) NSUInteger count;
- (void)flushWithTransaction;
@end
@interface CAPresentationModifier : NSObject
- (instancetype)initWithKeyPath:(NSString *)keyPath initialValue:(id)value additive:(BOOL)additive group:(CAPresentationModifierGroup *)group;
@property (strong) id value;
@end
@interface CAContext : NSObject
+ (CAContext *)remoteContext;
+ (CAContext *)localContext;
+ (void)setAllowsCGSConnections:(BOOL)flag;
@property (strong) CALayer *layer;
@end

static void
phases(const char *what)
{
    dispatch_semaphore_t last = dispatch_semaphore_create(0);
    for (int p = 0; p < 7; p++)
        [CATransaction addCommitHandler:^{
            printf("%s, phase %d: %u, main %d\n", what, p, [CATransaction currentState], pthread_main_np());
            if (p == 5)
                dispatch_semaphore_signal(last);
        } forPhase:p];
    if ([CATransaction currentState] == 2)
        [CATransaction commit];
    else
        [CATransaction flush];
    printf("%s, afterwards: %u, all ran %d\n", what, [CATransaction currentState],
           !dispatch_semaphore_wait(last, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC)));
}

int
main(void)
{
    @autoreleasepool {
        setbuf(stdout, NULL);
        Dl_info where;
        dladdr((__bridge void *)[CALayer class], &where);
        printf("%s\n", where.dli_fname);

        printf("nothing open: %u\n", [CATransaction currentState]);
        [CATransaction begin];
        printf("begun: %u\n", [CATransaction currentState]);
        [CATransaction commit];
        printf("committed: %u\n", [CATransaction currentState]);
        /* (one that shows: Finch opens no transaction for one that is in no tree) */
        CAContext *context = [CAContext localContext];
        CALayer *root = [CALayer layer], *box = [CALayer layer];
        box.opacity = .8f;
        [root addSublayer:box];
        context.layer = root;
        [CATransaction flush];
        root.opacity = .5;
        printf("a layer changed: %u\n", [CATransaction currentState]);
        [CATransaction begin];
        printf("and begun: %u\n", [CATransaction currentState]);
        [CATransaction commit];
        [CATransaction addCommitHandler:^{} forPhase:0];
        phases("implicit");
        [CATransaction begin];
        phases("explicit");

        CALayer *a = [CALayer layer], *b = [CALayer layer];
        [a addSublayer:b];
        a.speed = 2, a.timeOffset = 100, b.timeOffset = 10;
        printf("inherits its time: %d, %.1f", b.inheritsTiming, [b convertTime:50 fromLayer:nil]);
        b.inheritsTiming = NO;
        printf("; not: %d, %.1f\n", b.inheritsTiming, [b convertTime:50 fromLayer:nil]);
        printf("region outside drawing: %d\n", b.regionBeingDrawn != NULL);
        CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
        fade.highFrameRateReason = 0x5a0001;
        printf("reason: %#x, a copy's %#x\n", fade.highFrameRateReason, ((CAAnimation *)[fade copy]).highFrameRateReason);

        printf("shows %.2f", box.presentationLayer.opacity);
        CAPresentationModifierGroup *group = [CAPresentationModifierGroup groupWithCapacity:2];
        CAPresentationModifier *opacity = [[CAPresentationModifier alloc] initWithKeyPath:@"opacity" initialValue:@.4 additive:NO group:group];
        [box addPresentationModifier:opacity];
        [CATransaction flush];
        printf(", modified %.2f", box.presentationLayer.opacity);
        opacity.value = @.2;
        [group flushWithTransaction];
        [CATransaction flush];
        printf(", then %.2f; the layer's own %.2f, %lu in the group", box.presentationLayer.opacity, box.opacity, (unsigned long)group.count);
        [box removePresentationModifier:opacity];
        [CATransaction flush];
        printf("; removed %.2f\n", box.presentationLayer.opacity);

        [CAContext setAllowsCGSConnections:NO];
        printf("without the window server: %d\n", [CAContext localContext] != nil);
    }
    return 0;
}
