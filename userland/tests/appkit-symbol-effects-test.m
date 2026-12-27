/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* NSImageView's symbol effects, what of them is settled at once: how a symbol looks with
   effects put on without animation (hidden, bigger, smaller), what taking them off, others
   on top, and other images leave of that, and symbol images set with a transition; compared
   with Apple's. The looks are measured in the view's own drawing, in a window that isn't
   shown, against the plain symbol's, as Finch's symbols have their own shapes. */
#import <AppKit/AppKit.h>
#import <Symbols/Symbols.h>
#import <objc/runtime.h>

static NSWindow *window;
static NSImage *star, *heart, *caution;

/* The size and strength of what a view draws. */
typedef struct {
    double width, height, alpha, x, y;
} Ink;

static Ink
ink(NSView *v)
{
    [v layoutSubtreeIfNeeded];
    NSBitmapImageRep *r = [v bitmapImageRepForCachingDisplayInRect:v.bounds];
    [v cacheDisplayInRect:v.bounds toBitmapImageRep:r];
    NSInteger x0 = NSIntegerMax, x1 = -1, y0 = NSIntegerMax, y1 = -1;
    double most = 0;
    for (NSInteger y = 0; y < r.pixelsHigh; y++)
        for (NSInteger x = 0; x < r.pixelsWide; x++) {
            double a = [r colorAtX:x y:y].alphaComponent;
            most = MAX(most, a);
            if (a > 0.05) {
                x0 = MIN(x0, x), x1 = MAX(x1, x), y0 = MIN(y0, y), y1 = MAX(y1, y);
            }
        }
    double k = r.pixelsWide / v.bounds.size.width;
    return x1 < 0 ? (Ink){0} : (Ink){(x1 - x0 + 1) / k, (y1 - y0 + 1) / k, most, (x0 + x1 + 1) / k / 2, (y0 + y1 + 1) / k / 2};
}

static NSImageView *
view_with(NSImage *image)
{
    NSImageView *v = [[NSImageView alloc] initWithFrame:NSMakeRect(0, 0, 120, 120)];
    v.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:40 weight:NSFontWeightRegular];
    v.image = image;
    [window.contentView addSubview:v];
    return v;
}

static void
look(const char *what, NSImageView *v)
{
    Ink now = ink(v), plain = ink(view_with(v.image));
    if (!now.width) {
        printf("  %s: nothing\n", what);
        return;
    }
    double k = now.width / plain.width;
    printf("  %s: %s, %s, %s\n", what, k > 1.15 && k < 1.35 ? "a quarter bigger" : k > 0.4 && k < 0.6 ? "half" : k > 0.97 && k < 1.03 ? "its size" : "another size",
           fabs(now.alpha - plain.alpha) < 0.05 ? "solid" : "faint",
           fabs(now.x - plain.x) < 1.5 && fabs(now.y - plain.y) < 1.5 ? "in place" : "moved");
}

int
main(void)
{
    @autoreleasepool {
        [NSApplication sharedApplication];
        printf("%s\n", class_getImageName([NSImageView class]));
        window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 200, 200) styleMask:0 backing:NSBackingStoreBuffered defer:YES];
        NSImageSymbolConfiguration *big = [NSImageSymbolConfiguration configurationWithPointSize:40 weight:NSFontWeightRegular];
        star = [[NSImage imageWithSystemSymbolName:@"star.fill" accessibilityDescription:nil] imageWithSymbolConfiguration:big];
        heart = [[NSImage imageWithSystemSymbolName:@"heart.fill" accessibilityDescription:nil] imageWithSymbolConfiguration:big];
        caution = [NSImage imageNamed:NSImageNameCaution];
        NSSymbolEffectOptions *plain = [NSSymbolEffectOptions options];

        NSArray<NSSymbolEffect *> *all = @[
            [NSSymbolPulseEffect effect], [NSSymbolBounceEffect effect], [NSSymbolVariableColorEffect effect], [NSSymbolWiggleEffect effect],
            [NSSymbolRotateEffect effect], [NSSymbolBreatheEffect effect], [NSSymbolScaleEffect effect], [NSSymbolScaleEffect scaleUpEffect],
            [NSSymbolScaleEffect scaleDownEffect], [NSSymbolAppearEffect effect], [NSSymbolDisappearEffect effect],
            [NSSymbolDisappearEffect disappearUpEffect], [NSSymbolDrawOnEffect effect], [NSSymbolDrawOffEffect effect]
        ];
        puts("== not animated");
        for (NSSymbolEffect *e in all) {
            NSImageView *v = view_with(star);
            printf("%s\n", object_getClassName(e));
            [v addSymbolEffect:e options:plain animated:NO];
            look("on", v);
            [v removeSymbolEffectOfType:e options:plain animated:NO];
            look("type off", v);
            [v addSymbolEffect:[NSSymbolPulseEffect effect] options:plain animated:NO];
            look("pulse on", v);
            [v removeAllSymbolEffectsWithOptions:plain animated:NO];
            look("all off", v);
        }

        puts("== animated, then taken off");
        for (NSSymbolEffect *e in all) {
            NSImageView *v = view_with(star);
            printf("%s\n", object_getClassName(e));
            [v addSymbolEffect:e];
            [v removeSymbolEffectOfType:e];
            look("type off", v);
            [v addSymbolEffect:e options:[NSSymbolEffectOptions optionsWithRepeating]];
            [v removeAllSymbolEffects];
            look("all off", v);
        }

        puts("== together");
        NSImageView *v = view_with(star);
        [v addSymbolEffect:[NSSymbolScaleEffect scaleUpEffect] options:plain animated:NO];
        [v addSymbolEffect:[NSSymbolDisappearEffect effect] options:plain animated:NO];
        look("bigger, gone", v);
        [v addSymbolEffect:[NSSymbolAppearEffect effect] options:plain animated:NO];
        look("back", v);
        [v removeSymbolEffectOfType:[NSSymbolScaleEffect scaleDownEffect] options:plain animated:NO];
        look("scale off", v);
        [v addSymbolEffect:[NSSymbolScaleEffect effect] options:plain animated:NO];
        look("no scale", v);

        puts("== other images");
        [v addSymbolEffect:[NSSymbolScaleEffect scaleDownEffect] options:plain animated:NO];
        v.image = heart;
        look("another symbol", v);
        v.image = caution;
        look("not a symbol", v);
        v.image = star;
        look("a symbol again", v);
        v = view_with(caution);
        [v addSymbolEffect:[NSSymbolDisappearEffect effect] options:plain animated:NO];
        look("effect on no symbol", v);
        v.image = star;
        look("then a symbol", v);
        v = view_with(nil);
        [v addSymbolEffect:[NSSymbolDisappearEffect effect] options:plain animated:NO];
        v.image = star;
        look("effect on nothing, then a symbol", v);

        puts("== transitions");
        NSArray<NSSymbolContentTransition *> *transitions = @[
            [NSSymbolReplaceContentTransition transition], [NSSymbolReplaceContentTransition replaceUpUpTransition],
            [NSSymbolReplaceContentTransition replaceOffUpTransition],
            [NSSymbolReplaceContentTransition magicTransitionWithFallback:[NSSymbolReplaceContentTransition replaceDownUpTransition]],
            [NSSymbolAutomaticContentTransition transition]
        ];
        for (NSSymbolContentTransition *t in transitions) {
            v = view_with(star);
            [v setSymbolImage:heart withContentTransition:t];
            printf("%s: %s", object_getClassName(t), v.image == heart ? "heart" : "not yet");
            [v setSymbolImage:caution withContentTransition:t options:[NSSymbolEffectOptions optionsWithSpeed:2]];
            printf(", %s", v.image == caution ? "caution" : "not yet");
            [v setSymbolImage:star withContentTransition:t];
            printf(", %s\n", v.image == star ? "star" : "not yet");
            [v removeAllSymbolEffects];
            look("all off", v);
        }
        v = view_with(star);
        [v addSymbolEffect:[NSSymbolDisappearEffect effect] options:plain animated:NO];
        [v setSymbolImage:heart withContentTransition:[NSSymbolReplaceContentTransition transition]];
        look("replaced while gone", v);
        [v setSymbolImage:(id _Nonnull)nil withContentTransition:[NSSymbolReplaceContentTransition transition]];
        printf("nothing: %d\n", v.image == nil);
        [v setSymbolImage:star withContentTransition:(id _Nonnull)nil];
        [v addSymbolEffect:(id _Nonnull)nil];
        [v removeSymbolEffectOfType:(id _Nonnull)nil];
        printf("no transition: %d\n", v.image == star);
        look("and no effect", v);
        v.image = nil;
        printf("nothing drawn: %d\n", !ink(v).width);
        v.image = star;
        look("a symbol after nothing", v);
    }
    return 0;
}
