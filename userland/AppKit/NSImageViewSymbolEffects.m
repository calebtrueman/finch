/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * NSImageView's symbol effects: Symbols describes them, this keeps which are on a view and
 * draws its image as they have it at the moment. Finch's symbols are drawn in one piece, so
 * every effect moves, turns, scales or fades the whole symbol, as Apple's do for a symbol of
 * one layer. What follows from that:
 *   - "by layer" and "individually" are the whole symbol; variable colour fades all of it;
 *   - draw on and draw off appear and disappear, Apple's fallback for a symbol without
 *     drawing data;
 *   - magic replace is its fallback, Apple's for two symbols with nothing in common.
 * Lengths, sizes and curves are matched to what Apple's effects were measured doing.
 *
 * As in Apple's, an effect that isn't animated only leaves its state (hidden, or a scale),
 * taking an effect off stops its animation but keeps that state, taking all off clears it,
 * and images that aren't symbols have no effects at all.
 */
#import "NSControl_Finch.h"
#import <QuartzCore/QuartzCore.h>
#import <Symbols/Symbols.h>
#import <objc/runtime.h>

NSString *FinchSymbolImageName(NSImage *image);

/* What the descriptions hold (Symbols' own names; the numbers are in NSSymbolEffect.m). */
@protocol FinchSymbolEffectContents
@property (nonatomic, readonly) NSInteger _direction, _level, _style, _isClockwise, _inactiveStyle;
@property (nonatomic, readonly) double _angle;
@property (nonatomic, readonly) NSSymbolReplaceContentTransition *_fallback;
@end
@interface NSSymbolEffectOptions (FinchContents)
@property (nonatomic, readonly) double _speed;
@property (nonatomic, readonly) NSInteger _repeatBehavior; /* 0 the effect's own, 1 for ever, 2 a count */
@property (nonatomic, readonly) NSInteger _repeatCount;
@property (nonatomic, readonly) NSNumber *_repeatDelay;
@property (nonatomic, readonly) BOOL _prefersContinuous;
@end

typedef NS_ENUM(NSInteger, EffectKind) {
    EffectNone, EffectBounce, EffectPulse, EffectVariableColor, EffectScale, EffectAppear, EffectDisappear, EffectWiggle,
    EffectRotate, EffectBreathe, EffectDrawOn, EffectDrawOff, EffectReplace,
};

static EffectKind
kind_of(id effect)
{
    static const struct { __unsafe_unretained NSString *name; EffectKind kind; } kinds[] = {
        {@"NSSymbolBounceEffect", EffectBounce}, {@"NSSymbolPulseEffect", EffectPulse},
        {@"NSSymbolVariableColorEffect", EffectVariableColor}, {@"NSSymbolScaleEffect", EffectScale},
        {@"NSSymbolAppearEffect", EffectAppear}, {@"NSSymbolDisappearEffect", EffectDisappear},
        {@"NSSymbolWiggleEffect", EffectWiggle}, {@"NSSymbolRotateEffect", EffectRotate},
        {@"NSSymbolBreatheEffect", EffectBreathe}, {@"NSSymbolDrawOnEffect", EffectDrawOn},
        {@"NSSymbolDrawOffEffect", EffectDrawOff}, {@"NSSymbolContentTransition", EffectReplace},
    };
    for (size_t i = 0; i < sizeof kinds / sizeof *kinds; i++)
        if ([effect isKindOfClass:NSClassFromString(kinds[i].name)])
            return kinds[i].kind;
    return EffectNone;
}

/* How the symbol looks: about its centre, y up, angles clockwise in degrees. */
typedef struct {
    CGFloat alpha, scale, angle, dx, dy;
} Look;

#pragma mark Curves

/* 0 to 1 with a slow start and end. An exponent above 1 starts later, below 1 sooner. */
static double
ease(double x, double exponent)
{
    double s = sin(M_PI_2 * pow(MIN(MAX(x, 0), 1), exponent));
    return s * s;
}

static double
between(double a, double b, double p)
{
    return a + (b - a) * p;
}

/* A swing through values at given times, eased between them. */
static double
swing(double t, const double (*keys)[2], size_t n)
{
    for (size_t i = 1; i < n; i++)
        if (t < keys[i][0])
            return between(keys[i - 1][1], keys[i][1], ease((t - keys[i - 1][0]) / (keys[i][0] - keys[i - 1][0]), 1));
    return keys[n - 1][1];
}

/* A quarter in at 0.25 on both, out flat: the timing curve rotation follows. */
static double
rotation_curve(double x)
{
    double lo = 0, hi = 1, u = x;
    for (int i = 0; i < 24; i++) {
        double v = 1 - u, at = 3 * v * v * u * 0.25 + 3 * v * u * u * 0.25 + u * u * u;
        if (at < x)
            lo = u;
        else
            hi = u;
        u = (lo + hi) / 2;
    }
    double v = 1 - u;
    return 3 * v * v * u * 0.25 + 3 * v * u * u + u * u * u;
}

#pragma mark One effect running

@interface FinchSymbolAnimation : NSObject {
  @public
    EffectKind _kind;
    id _effect;
    double _start, _speed, _delay;
    NSInteger _count; /* 0: for ever */
    BOOL _continuous;
    double _fromScale, _toScale; /* a scale effect's */
    NSImage *_from;              /* a replacement's old image */
}
@end

@implementation FinchSymbolAnimation

- (void)dealloc
{
    [_effect release];
    [_from release];
    [super dealloc];
}

- (double)cycle
{
    switch (_kind) {
    case EffectBounce: return 0.7;
    case EffectPulse: return 2;
    case EffectVariableColor: return 4 / 3.;
    case EffectDisappear:
    case EffectDrawOff: return 1 / 6.;
    case EffectWiggle: return 0.9375;
    case EffectRotate: return 2;
    case EffectBreathe: return 3;
    case EffectReplace: return [_effect _style] == 3 ? 0.25 : 0.5;
    default: return 0.25;
    }
}

/* When it is over, in the time -lookAt: takes. */
- (double)end
{
    if (!_count)
        return INFINITY;
    double tail = _kind == EffectVariableColor ? 1 / 3. : 0;
    return _start + (_count * [self cycle] + (_count - 1) * _delay + tail) / _speed;
}

/* When the cycle under way at a time is over: where another of the same kind takes over. */
- (double)cycleEndAfter:(double)now
{
    double period = ([self cycle] + _delay) / _speed;
    double end = _start + (floor(MAX(now - _start, 0) / period) + 1) * period - _delay / _speed;
    return MIN(MAX(end, now), [self end]);
}

- (Look)lookAt:(double)now forSize:(CGFloat)size
{
    Look l = {1, 1, 0, 0, 0};
    double t = MAX(now - _start, 0) * _speed, cycle = [self cycle];
    NSInteger done = (NSInteger)MIN(floor(t / (cycle + _delay)), 1e9);
    double u = t - done * (cycle + _delay);
    BOOL last = _count && done >= _count;
    if (last || u > cycle)
        u = cycle; /* resting between repeats, or over */
    double x = u / cycle;
    switch (_kind) {
    case EffectBounce: {
        static const double keys[][2] = {{0, 0}, {0.2167, 0.25}, {0.4333, -0.09}, {0.7, 0}};
        double by = _continuous ? 0.05 * sin(2 * M_PI * t / 0.4425) : swing(u, keys, 4);
        l.scale = [_effect _direction] == 2 ? 1 - by : 1 + by;
        break;
    }
    case EffectPulse:
        l.alpha = 0.65 + 0.35 * cos(2 * M_PI * x);
        break;
    case EffectBreathe:
        l.scale = 1.1 - 0.1 * cos(2 * M_PI * x);
        if ([_effect _style] != 2)
            l.alpha = 0.65 + 0.35 * cos(2 * M_PI * x);
        break;
    case EffectVariableColor: {
        /* dim, lighting, lit, dimming: a third of a second each */
        double low = [_effect _inactiveStyle] == 1 ? 0 : 0.3;
        if (t < 1 / 3. || last)
            break;
        double v = (t - done * cycle) * 3;
        l.alpha = v < 1 ? low : v < 2 ? between(low, 1, ease(v - 1, 1)) : v < 3 ? 1 : between(1, low, ease(v - 3, 1));
        break;
    }
    case EffectScale:
        /* (shrinking starts later than growing) */
        l.scale = between(_fromScale, _toScale, ease(x, _toScale < _fromScale ? 1.55 : 1));
        break;
    case EffectAppear:
    case EffectDrawOn:
        l.alpha = ease(x, 1);
        l.scale = between(_kind == EffectAppear && [_effect _style] == 2 ? 1.25 : 0.75, 1, ease(x, 0.65));
        break;
    case EffectDisappear:
    case EffectDrawOff:
        l.alpha = 1 - ease(x, 1);
        l.scale = between(1, _kind == EffectDisappear && [_effect _style] == 1 ? 1.25 : 0.75, ease(x, 1.4));
        break;
    case EffectWiggle: {
        static const double keys[][2] = {{0, 0}, {0.17, 10}, {0.335, -8}, {0.5, 6}, {0.67, -5}, {0.9375, 0}};
        double by = _continuous ? 4.87 * sin(6 * M_PI * t) : swing(u, keys, 6);
        if ([_effect _style] == 3) {
            double a = [_effect _angle] * M_PI / 180, d = by * 0.006 * size;
            l.dx = d * cos(a);
            l.dy = -d * sin(a);
        } else {
            l.angle = [_effect _style] == 2 ? -by : by;
        }
        break;
    }
    case EffectRotate: {
        double turn = _continuous ? (t < 1 ? 90 * t * t : 180 * t - 90) : 360 * rotation_curve(x);
        l.angle = [_effect _isClockwise] == 2 ? -turn : turn;
        break;
    }
    default:
        break;
    }
    return l;
}

/* A replacement: the old image goes in the first half, then the new one comes. */
- (Look)replacementAt:(double)now old:(BOOL *)old
{
    Look l = {1, 1, 0, 0, 0};
    double t = MAX(now - _start, 0) * _speed, cycle = [self cycle];
    double u = _count && t >= _count * cycle + (_count - 1) * _delay ? cycle : MIN(fmod(t, cycle + _delay), cycle);
    NSInteger style = [_effect _style];
    *old = style != 3 && u < 0.25;
    if (*old) {
        l.scale = style == 2 ? between(1, 1.25, ease(u * 4, 1)) : between(1, 0.5, ease(u * 4, 1.55));
        l.alpha = style == 2 ? 1 - ease(u * 4, 1) : 1;
    } else {
        double x = (style == 3 ? u : u - 0.25) * 4;
        l.scale = between(0.5, 1, ease(x, 0.65));
        l.alpha = ease(x, 1);
    }
    return l;
}

@end

#pragma mark A view's effects

@interface FinchSymbolEffects : NSObject {
  @public
    NSMutableArray<FinchSymbolAnimation *> *_running;
    BOOL _hidden;
    NSInteger _level; /* the scale effect in force: 1 up, 2 down */
    NSTimer *_timer;
}
@end

@implementation FinchSymbolEffects

- (instancetype)init
{
    if ((self = [super init]))
        _running = [[NSMutableArray alloc] init];
    return self;
}

- (void)dealloc
{
    [_timer invalidate];
    [_timer release];
    [_running release];
    [super dealloc];
}

- (void)finishBefore:(double)now
{
    for (NSUInteger i = [_running count]; i > 0; i--)
        if ([_running[i - 1] end] <= now)
            [_running removeObjectAtIndex:i - 1];
}

- (void)stop:(EffectKind)kind
{
    for (NSUInteger i = [_running count]; i > 0; i--)
        if (_running[i - 1]->_kind == kind)
            [_running removeObjectAtIndex:i - 1];
}

- (void)stopTimer
{
    [_timer invalidate];
    [_timer release];
    _timer = nil;
}

/* Redraws the view while anything runs and it can be seen. Drawing starts it again. */
- (void)runTimerForView:(NSView *)view
{
    if (_timer || ![_running count] || ![[view window] isVisible])
        return;
    __weak NSView *weakView = view;
    __block FinchSymbolEffects *effects = self; /* (the timer goes with it) */
    _timer = [[NSTimer timerWithTimeInterval:1 / 60. repeats:YES block:^(NSTimer *timer) {
        NSView *v = weakView;
        if (!v) {
            [timer invalidate];
            return;
        }
        [v setNeedsDisplay:YES]; /* (once more after the last, for where it ends) */
        [effects finishBefore:CACurrentMediaTime()];
        if (![effects->_running count] || ![[v window] isVisible] || [v isHiddenOrHasHiddenAncestor])
            [effects stopTimer];
    }] retain];
    [[NSRunLoop currentRunLoop] addTimer:_timer forMode:NSRunLoopCommonModes];
}

@end

static char effects_key;

static FinchSymbolEffects *
effects_of(NSView *view)
{
    return objc_getAssociatedObject(view, &effects_key);
}

/* The view's effects, made if its image can have them. */
static FinchSymbolEffects *
make_effects(NSImageView *view)
{
    NSImage *image = [view image];
    if (!image || !FinchSymbolImageName(image))
        return nil;
    FinchSymbolEffects *e = effects_of(view);
    if (!e) {
        e = [[FinchSymbolEffects alloc] init];
        objc_setAssociatedObject(view, &effects_key, e, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [e release];
    }
    return e;
}

static double
scale_for(NSInteger level)
{
    return level == 1 ? 1.25 : level == 2 ? 0.5 : 1;
}

static FinchSymbolAnimation *
animation(EffectKind kind, id effect, NSSymbolEffectOptions *options, double now)
{
    FinchSymbolAnimation *a = [[[FinchSymbolAnimation alloc] init] autorelease];
    a->_kind = kind;
    a->_effect = [effect retain];
    a->_start = now;
    double speed = options ? [options _speed] : 1;
    a->_speed = speed >= 0.5 ? MIN(speed, 2) : 0.5; /* from half to twice as fast, as Apple's */
    a->_delay = kind == EffectWiggle || kind == EffectRotate ? 1 : 0;
    if ([options _repeatDelay])
        a->_delay = MAX([[options _repeatDelay] doubleValue], 0);
    switch ([options _repeatBehavior]) {
    case 1: a->_count = 0; break;
    case 2: a->_count = MAX([options _repeatCount], 1); break;
    default: a->_count = kind == EffectPulse ? 3 : 1; break;
    }
    a->_continuous = !a->_count && [options _prefersContinuous];
    if (a->_continuous)
        a->_delay = 0;
    return a;
}

BOOL
FinchDrawSymbolEffects(NSView *view, NSImage *image, NSRect rect, NSImageScaling scaling, NSImageAlignment align, CGFloat alpha)
{
    if (![view isKindOfClass:[NSImageView class]])
        return NO;
    FinchSymbolEffects *e = effects_of(view);
    if (!e)
        return NO;
    if (!image || !FinchSymbolImageName(image)) {
        /* Another symbol keeps the effects; any other image, or none, ends them once shown. */
        objc_setAssociatedObject(view, &effects_key, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return NO;
    }
    double now = CACurrentMediaTime();
    [e finishBefore:now];
    NSRect r = FinchImageRectInRect(image, rect, scaling, align, [view isFlipped]);
    CGFloat size = r.size.height;

    Look look = {e->_hidden ? 0 : 1, scale_for(e->_level), 0, 0, 0};
    for (FinchSymbolAnimation *a in e->_running) {
        if (a->_start > now) /* waiting its turn */
            continue;
        Look l;
        if (a->_kind == EffectReplace) {
            BOOL old;
            l = [a replacementAt:now old:&old];
            if (old) {
                image = a->_from;
                r = FinchImageRectInRect(image, rect, scaling, align, [view isFlipped]);
            }
        } else {
            l = [a lookAt:now forSize:size];
            if (a->_kind == EffectDisappear || a->_kind == EffectDrawOff)
                look.alpha = 1; /* on its way out: not hidden yet */
            else if (a->_kind == EffectScale)
                look.scale = 1; /* (its scale is the whole of it) */
        }
        look.alpha *= l.alpha;
        look.scale *= l.scale;
        look.angle += l.angle;
        look.dx += l.dx;
        look.dy += l.dy;
    }
    [e runTimerForView:view];
    if (look.alpha <= 0 || NSIsEmptyRect(r))
        return YES;
    CGFloat up = [view isFlipped] ? -1 : 1;
    [NSGraphicsContext saveGraphicsState];
    NSAffineTransform *t = [NSAffineTransform transform];
    [t translateXBy:NSMidX(r) + look.dx yBy:NSMidY(r) + look.dy * up];
    [t rotateByDegrees:-look.angle * up];
    [t scaleBy:look.scale];
    [t translateXBy:-NSMidX(r) yBy:-NSMidY(r)];
    [t concat];
    [image drawInRect:r fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:alpha * look.alpha
        respectFlipped:YES hints:nil];
    [NSGraphicsContext restoreGraphicsState];
    return YES;
}

@implementation NSImageView (FinchSymbolEffects)

- (void)addSymbolEffect:(NSSymbolEffect *)symbolEffect
{
    [self addSymbolEffect:symbolEffect options:[NSSymbolEffectOptions options]];
}
- (void)addSymbolEffect:(NSSymbolEffect *)symbolEffect options:(NSSymbolEffectOptions *)options
{
    [self addSymbolEffect:symbolEffect options:options animated:YES];
}
- (void)addSymbolEffect:(NSSymbolEffect *)symbolEffect options:(NSSymbolEffectOptions *)options animated:(BOOL)animated
{
    EffectKind kind = kind_of(symbolEffect);
    FinchSymbolEffects *e = kind == EffectNone || kind == EffectReplace ? nil : make_effects(self);
    if (!e)
        return;
    double now = CACurrentMediaTime();
    [e finishBefore:now];
    if (kind == EffectWiggle && [(id)symbolEffect _style] >= 4) {
        /* forward is the way text goes */
        BOOL right = ([(id)symbolEffect _style] == 4) == ([self userInterfaceLayoutDirection] == NSUserInterfaceLayoutDirectionLeftToRight);
        symbolEffect = right ? [NSSymbolWiggleEffect wiggleRightEffect] : [NSSymbolWiggleEffect wiggleLeftEffect];
    } else if (kind == EffectWiggle && ![(id)symbolEffect _style]) {
        symbolEffect = [NSSymbolWiggleEffect wiggleRightEffect]; /* what Apple's does with most symbols */
    }
    double from = scale_for(e->_level);
    e->_hidden = kind == EffectDisappear || kind == EffectDrawOff;
    if (kind == EffectScale)
        e->_level = [(id)symbolEffect _level];
    if (animated) {
        FinchSymbolAnimation *a = animation(kind, symbolEffect, options, now);
        a->_fromScale = from;
        a->_toScale = scale_for(e->_level);
        if (kind == EffectScale)
            [e stop:EffectScale];
        /* coming and going replace each other */
        if (e->_hidden || kind == EffectAppear || kind == EffectDrawOn)
            for (NSNumber *other in @[ @(EffectAppear), @(EffectDisappear), @(EffectDrawOn), @(EffectDrawOff) ])
                [e stop:[other integerValue]];
        /* the same effect again starts when this turn of it is over */
        for (NSInteger i = [e->_running count] - 1; i >= 0; i--) {
            FinchSymbolAnimation *b = e->_running[i];
            if (b->_kind != kind)
                continue;
            if (b->_start > now) {
                a->_start = b->_start;
                [e->_running removeObjectAtIndex:i];
            } else {
                a->_start = MAX(a->_start, [b cycleEndAfter:now]);
                b->_count = MAX((NSInteger)llround(((a->_start - b->_start) * b->_speed + b->_delay) / ([b cycle] + b->_delay)), 1);
            }
        }
        [e->_running addObject:a];
        [e runTimerForView:self];
    }
    [self setNeedsDisplay:YES];
}

- (void)removeSymbolEffectOfType:(NSSymbolEffect *)symbolEffect
{
    [self removeSymbolEffectOfType:symbolEffect options:[NSSymbolEffectOptions options]];
}
- (void)removeSymbolEffectOfType:(NSSymbolEffect *)symbolEffect options:(NSSymbolEffectOptions *)options
{
    [self removeSymbolEffectOfType:symbolEffect options:options animated:YES];
}
- (void)removeSymbolEffectOfType:(NSSymbolEffect *)symbolEffect options:(NSSymbolEffectOptions *)options animated:(BOOL)animated
{
    FinchSymbolEffects *e = effects_of(self);
    if (!e || !symbolEffect)
        return;
    [e stop:kind_of(symbolEffect)];
    [self setNeedsDisplay:YES];
}

- (void)removeAllSymbolEffects { [self removeAllSymbolEffectsWithOptions:[NSSymbolEffectOptions options]]; }
- (void)removeAllSymbolEffectsWithOptions:(NSSymbolEffectOptions *)options
{
    [self removeAllSymbolEffectsWithOptions:options animated:YES];
}
- (void)removeAllSymbolEffectsWithOptions:(NSSymbolEffectOptions *)options animated:(BOOL)animated
{
    if (!effects_of(self))
        return;
    objc_setAssociatedObject(self, &effects_key, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [self setNeedsDisplay:YES];
}

- (void)setSymbolImage:(NSImage *)image withContentTransition:(NSSymbolContentTransition *)transition
{
    [self setSymbolImage:image withContentTransition:transition options:[NSSymbolEffectOptions options]];
}
- (void)setSymbolImage:(NSImage *)image withContentTransition:(NSSymbolContentTransition *)transition options:(NSSymbolEffectOptions *)options
{
    FinchSymbolEffects *e = image && transition && FinchSymbolImageName(image) ? make_effects(self) : nil;
    if (e) {
        id replace = transition;
        if ([replace respondsToSelector:@selector(_fallback)] && [replace _fallback])
            replace = [replace _fallback];
        if (![replace isKindOfClass:[NSSymbolReplaceContentTransition class]])
            replace = [NSSymbolReplaceContentTransition transition]; /* automatic */
        [e stop:EffectReplace];
        FinchSymbolAnimation *a = animation(EffectReplace, replace, options, CACurrentMediaTime());
        a->_from = [[self image] retain];
        [e->_running addObject:a];
        [e runTimerForView:self];
    }
    [self setImage:image];
}

@end
