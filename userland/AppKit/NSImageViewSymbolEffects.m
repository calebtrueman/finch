/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * NSImageView's symbol effects: Symbols describes them, this keeps which are on a view and
 * draws its image as they have it at the moment. Layers go one after another, as Apple's do by
 * themselves; only an effect asked for by whole symbol moves a symbol of several as one.
 * Rotation turns the whole symbol and a pulse fades it. What is left of Finch's symbols
 * having no drawing data and no paths to match:
 *   - "individually" is by layer;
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
/* NSSystemImages.m: a symbol's layers, the first to move first (nil: it has one), and the first that shows a value. */
NSArray<NSImage *> *FinchSymbolLayerImages(NSImage *image);
NSUInteger FinchSymbolFirstVariableLayer(NSImage *image);

/* What the descriptions hold (Symbols' own names; the numbers are in NSSymbolEffect.m). */
@protocol FinchSymbolEffectContents
@property (nonatomic, readonly) NSInteger _direction, _level, _style, _isClockwise, _inactiveStyle, _layerBehavior, _fillStyle, _playbackStyle;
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

/* A layer of a symbol: 0 moves first. */
typedef struct {
    NSInteger k, n;             /* which of how many */
    NSInteger variable, variables; /* for a value: which of how many (-1: this one isn't) */
} Layer;

static double
clamped(double x)
{
    return MIN(MAX(x, 0), 1);
}

/* How far one layer is when the whole is at x: they start one after another and end together, */
static double
staggered_start(double x, NSInteger before, NSInteger n)
{
    double late = n > 1 ? before * MIN(0.2, 0.6 / (n - 1)) : 0;
    return clamped((x - late) / (1 - late));
}

/* or start together and end one after another. */
static double
staggered_end(double x, NSInteger after, NSInteger n)
{
    return clamped(x / (1 - (n > 1 ? after * MIN(0.2, 0.6 / (n - 1)) : 0)));
}

/* How much later a layer begins to swing; the settling ends together. */
static double
lag(Layer y, double most, double all)
{
    return y.n > 1 ? y.k * MIN(most, all / (y.n - 1)) : 0;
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
    NSInteger _variables;        /* how many of the symbol's layers a variable colour runs through (0: it fades all) */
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
    case EffectVariableColor: {
        if (!_variables)
            return 4 / 3.;
        BOOL back = [_effect _playbackStyle] == 1;
        if ([_effect _fillStyle] != 1) /* lit in a second, held, out in a third (or one by one), a pause */
            return back ? 8 / 3. : 2;
        return back && _variables > 1 ? 2. * (_variables - 1) / _variables : 4 / 3. + 1. / _variables;
    }
    case EffectDisappear:
    case EffectDrawOff: return 1 / 6.;
    case EffectWiggle: return 0.9375;
    case EffectRotate: return 2;
    case EffectBreathe: return 3;
    case EffectReplace: return [_effect _style] == 3 ? 0.25 : 0.5;
    default: return 0.25;
    }
}

/* Asked for by whole symbol (variable colour can't be). */
- (BOOL)movesWhole
{
    return [_effect respondsToSelector:@selector(_layerBehavior)] && [_effect _layerBehavior] == 2;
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

/* How bright a layer for a value is, u into a cycle: 0 to 1. */
- (double)lit:(Layer)y at:(double)u
{
    double m = y.variables, at = u * m - y.variable; /* 0 to 1: its own turn */
    BOOL back = [_effect _playbackStyle] == 1;
    if ([_effect _fillStyle] == 1) { /* one at a time */
        if (!back || m < 2)
            return at < 1 ? ease(at, 1) : 1 - ease(at - 1, 1);
        double top = m - 1, where = u * m - 1; /* (the first is full a turn in) */
        where = where < 0 ? where : fmod(where, 2 * top);
        return ease(1 - fabs((where > top ? 2 * top - where : where) - y.variable), 1);
    }
    if (u < 4 / 3.)
        return ease(at, 1);
    u -= 4 / 3.;
    return 1 - (back ? ease(u * m - (m - 1 - y.variable), 1) : ease(u * 3, 1));
}

- (Look)lookAt:(double)now forSize:(CGFloat)size layer:(Layer)y
{
    Look l = {1, 1, 0, 0, 0};
    double t = MAX(now - _start, 0) * _speed, cycle = [self cycle];
    NSInteger done = (NSInteger)MIN(floor(t / (cycle + _delay)), 1e9);
    double u = t - done * (cycle + _delay);
    BOOL last = _count && done >= _count;
    if (last || u > cycle)
        u = cycle; /* resting between repeats, or over */
    double x = u / cycle;
    if ([self movesWhole]) /* the whole symbol */
        y.k = 0, y.n = 1;
    /* (a single layer's curves were measured closer: growing is sooner, shrinking later) */
    double sooner = y.n > 1 ? 1 : 0.65, later = y.n > 1 ? 1 : 1.55;
    switch (_kind) {
    case EffectBounce: {
        double d = lag(y, 0.05, 0.15);
        const double keys[][2] = {{0, 0}, {d, 0}, {0.2167 + d, 0.25}, {0.4333 + d, -0.09}, {0.7, 0}};
        double by = _continuous ? 0.05 * sin(2 * M_PI * t / 0.4425) : swing(u, keys, 5);
        l.scale = [_effect _direction] == 2 ? 1 - by : 1 + by;
        break;
    }
    case EffectPulse:
        l.alpha = 0.65 + 0.35 * cos(2 * M_PI * x);
        break;
    case EffectBreathe: {
        double all = 3 - (y.n > 1 ? MIN(0.125, 0.375 / (y.n - 1)) * (y.n - 1) : 0);
        x = clamped((u - lag(y, 0.125, 0.375)) / all);
        l.scale = 1.1 - 0.1 * cos(2 * M_PI * x);
        if ([_effect _style] != 2)
            l.alpha = 0.65 + 0.35 * cos(2 * M_PI * x);
        break;
    }
    case EffectVariableColor: {
        /* dim, lighting, lit, dimming: a third of a second each */
        double low = [_effect _inactiveStyle] == 1 ? 0 : 0.3;
        if (_variables) {
            /* All go dim, then light in turn; at last all are lit again. */
            double over = _count ? _count * cycle + (_count - 1) * _delay : INFINITY;
            if (y.variable < 0)
                break;
            if (t < 1 / 3.) {
                l.alpha = between(1, low, ease(t * 3, 1));
                break;
            }
            double from = MIN(t, over) - 1 / 3.;
            l.alpha = between(low, 1, [self lit:y at:MIN(fmod(from, cycle + _delay), cycle)]);
            if (t > over)
                l.alpha = between(l.alpha, 1, ease((t - over) * 3, 1));
            break;
        }
        if (t < 1 / 3. || last)
            break;
        double v = (t - done * cycle) * 3;
        l.alpha = v < 1 ? low : v < 2 ? between(low, 1, ease(v - 1, 1)) : v < 3 ? 1 : between(1, low, ease(v - 3, 1));
        break;
    }
    case EffectScale:
        /* (shrinking starts later than growing) */
        x = _toScale < _fromScale ? staggered_start(x, y.n - 1 - y.k, y.n) : staggered_end(x, y.n - 1 - y.k, y.n);
        l.scale = between(_fromScale, _toScale, ease(x, _toScale < _fromScale ? later : 1));
        break;
    case EffectAppear:
    case EffectDrawOn:
        x = staggered_start(x, y.k, y.n);
        l.alpha = ease(x, 1);
        l.scale = between(_kind == EffectAppear && [_effect _style] == 2 ? 1.25 : 0.75, 1, ease(x, sooner));
        break;
    case EffectDisappear:
    case EffectDrawOff:
        x = staggered_start(x, y.n - 1 - y.k, y.n);
        l.alpha = 1 - ease(x, 1);
        l.scale = between(1, _kind == EffectDisappear && [_effect _style] == 1 ? 1.25 : 0.75, ease(x, y.n > 1 ? 1 : 1.4));
        break;
    case EffectWiggle: {
        double late = lag(y, 0.05, 0.15);
        const double keys[][2] = {{0, 0},           {late, 0},        {0.17 + late, 10}, {0.335 + late, -8},
                                  {0.5 + late, 6}, {0.67 + late, -5}, {0.9375, 0}};
        double by = _continuous ? 4.87 * sin(6 * M_PI * t) : swing(u, keys, 7);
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
- (BOOL)replacementShowsOldAt:(double)now
{
    double t = MAX(now - _start, 0) * _speed, cycle = [self cycle];
    return [_effect _style] != 3 && !(_count && t >= _count * cycle + (_count - 1) * _delay) && MIN(fmod(t, cycle + _delay), cycle) < 0.25;
}

- (Look)replacementAt:(double)now layer:(Layer)y
{
    Look l = {1, 1, 0, 0, 0};
    double t = MAX(now - _start, 0) * _speed, cycle = [self cycle];
    double u = _count && t >= _count * cycle + (_count - 1) * _delay ? cycle : MIN(fmod(t, cycle + _delay), cycle);
    NSInteger style = [_effect _style];
    if ([self movesWhole])
        y.k = 0, y.n = 1;
    if ([self replacementShowsOldAt:now]) {
        double x = staggered_start(u * 4, y.n - 1 - y.k, y.n);
        l.scale = style == 2 ? between(1, 1.25, ease(x, 1)) : between(1, 0.5, ease(x, y.n > 1 ? 1 : 1.55));
        l.alpha = style == 2 ? 1 - ease(x, 1) : 1;
    } else {
        /* (the new one is there at once, small) */
        double x = staggered_end((style == 3 ? u : u - 0.25) * 4, y.n - 1 - y.k, y.n);
        l.scale = between(0.5, 1, ease(x, y.n > 1 ? 1 : 0.65));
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

/* Which of a symbol's layers show a value: how many, and from which on. */
static NSInteger
variable_layers(NSImage *image, NSInteger *first)
{
    NSUInteger v = FinchSymbolFirstVariableLayer(image), n = [FinchSymbolLayerImages(image) count];
    *first = v < n ? (NSInteger)v : 0;
    return v < n ? (NSInteger)(n - v) : 0;
}

@implementation FinchSymbolEffects (Looks)

/* What is to be seen at a time: a view's image, or the one it replaces. */
- (NSImage *)imageFor:(NSImage *)image at:(double)now
{
    for (FinchSymbolAnimation *a in _running)
        if (a->_kind == EffectReplace && a->_start <= now && [a replacementShowsOldAt:now])
            return a->_from;
    return image;
}

/* How each of its layers looks then. Returns how many looks there are: 1 when it is the same for all. */
- (NSInteger)looks:(Look *)looks of:(NSImage *)image at:(double)now size:(CGFloat)size
{
    NSInteger n = MIN(MAX((NSInteger)[FinchSymbolLayerImages(image) count], 1), 16), first, variables = variable_layers(image, &first);
    for (NSInteger k = 0; k < n; k++) {
        Layer y = {k, n, variables && k >= first ? k - first : -1, variables};
        Look look = {_hidden ? 0 : 1, scale_for(_level), 0, 0, 0};
        for (FinchSymbolAnimation *a in _running) {
            if (a->_start > now) /* waiting its turn */
                continue;
            Look l;
            if (a->_kind == EffectReplace) {
                l = [a replacementAt:now layer:y];
            } else {
                if (a->_kind == EffectVariableColor)
                    a->_variables = variables;
                l = [a lookAt:now forSize:size layer:y];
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
        looks[k] = look;
    }
    for (NSInteger k = 1; k < n; k++)
        if (looks[k].alpha != looks[0].alpha || looks[k].scale != looks[0].scale || looks[k].angle != looks[0].angle ||
            looks[k].dx != looks[0].dx || looks[k].dy != looks[0].dy)
            return n;
    return 1;
}

@end

static void
draw_look(NSImage *image, Look look, NSRect r, CGFloat alpha, CGFloat up)
{
    if (look.alpha <= 0)
        return;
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
    image = [e imageFor:image at:now];
    NSRect r = FinchImageRectInRect(image, rect, scaling, align, [view isFlipped]);
    Look looks[16];
    NSInteger n = [e looks:looks of:image at:now size:r.size.height];
    [e runTimerForView:view];
    if (NSIsEmptyRect(r))
        return YES;
    CGFloat up = [view isFlipped] ? -1 : 1;
    if (n == 1) {
        draw_look(image, looks[0], r, alpha, up);
        return YES;
    }
    NSArray<NSImage *> *layers = FinchSymbolLayerImages(image);
    for (NSInteger k = n; k-- > 0;) /* (the front ones move first) */
        draw_look(layers[k], looks[k], r, alpha, up);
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
        NSInteger first;
        a->_variables = kind == EffectVariableColor ? variable_layers([self image], &first) : 0;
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

/* For tests: how each layer looks some seconds after the first effect under way began: opacity, scale and angle. */
- (NSArray<NSArray<NSNumber *> *> *)_finchSymbolLooksAfter:(double)seconds
{
    FinchSymbolEffects *e = effects_of(self);
    if (![e->_running count])
        return @[];
    double now = e->_running[0]->_start + seconds;
    NSImage *image = [e imageFor:[self image] at:now];
    Look looks[16];
    NSInteger n = [e looks:looks of:image at:now size:[image size].height];
    NSMutableArray *all = [NSMutableArray array];
    for (NSInteger k = 0; k < n; k++)
        [all addObject:@[ @(looks[k].alpha), @(looks[k].scale), @(looks[k].angle) ]];
    return all;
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
