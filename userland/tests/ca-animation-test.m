/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Core Animation playing its animations: what presentation layers show at given times, which
 * implicit animations a change adds, and when delegates and completion blocks are told. The tree
 * hangs from a CARenderer, so nothing is shown; the layers' own clock is stopped (speed 0) and
 * moved by hand, so the values don't depend on when this runs. The same on macOS and Finch. */
#import <OpenGL/OpenGL.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>

static CALayer *root;

static NSString *
text(id v)
{
    if (!v || v == [NSNull null]) return v ? @"null" : @"nil";
    if (CFGetTypeID((__bridge CFTypeRef)v) == CGColorGetTypeID()) {
        const CGFloat *c = CGColorGetComponents((__bridge CGColorRef)v);
        NSMutableString *s = [NSMutableString stringWithString:@"color"];
        for (size_t i = 0; i < CGColorGetNumberOfComponents((__bridge CGColorRef)v); i++) [s appendFormat:@" %.3f", c[i]];
        return s;
    }
    if ([v isKindOfClass:[NSNumber class]]) return [NSString stringWithFormat:@"%.3f", [v doubleValue]];
    if ([v isKindOfClass:[NSValue class]]) {
        NSUInteger size = 0;
        NSGetSizeAndAlignment([v objCType], &size, NULL);
        double d[16] = {0};
        [v getValue:d size:MIN(size, sizeof d)];
        NSMutableString *s = [NSMutableString string];
        for (NSUInteger i = 0; i < MIN(size, sizeof d) / 8; i++) [s appendFormat:i ? @" %.3f" : @"%.3f", fabs(d[i]) < 0.0005 ? 0 : d[i]];
        return s;
    }
    return [NSString stringWithFormat:@"%s", object_getClassName(v)];
}

/* The clock of the tree, in the time its animations are given in. */
static void
at(double t)
{
    root.timeOffset = 10 + t;
    [CATransaction flush];
}

static void
play(const char *name, CAAnimation *a, CALayer *l, NSString *path, const double *times, int count)
{
    a.beginTime = 10;
    a.removedOnCompletion = NO;
    [l addAnimation:a forKey:@"test"];
    printf("%s:", name);
    for (int i = 0; i < count; i++) {
        at(times[i]);
        printf(" | %s", text([l.presentationLayer valueForKeyPath:path]).UTF8String);
    }
    printf("\n");
    [l removeAnimationForKey:@"test"];
    at(0);
}
#define PLAY(name, a, l, path, ...)                                              \
    do {                                                                         \
        const double times_[] = {__VA_ARGS__};                                   \
        play(name, a, l, path, times_, (int)(sizeof times_ / sizeof *times_));   \
    } while (0)

static CALayer *
fresh(void)
{
    CALayer *l = [CALayer layer];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    l.bounds = CGRectMake(0, 0, 40, 20);
    l.position = CGPointMake(5, 6);
    l.opacity = 0.8f;
    [root addSublayer:l];
    [CATransaction commit];
    [CATransaction flush];
    return l;
}

static CABasicAnimation *
basic(NSString *path, id from, id to, id by, double duration)
{
    CABasicAnimation *a = [CABasicAnimation animationWithKeyPath:path];
    a.fromValue = from, a.toValue = to, a.byValue = by, a.duration = duration;
    return a;
}

static NSValue *P(double x, double y) { return [NSValue valueWithPoint:NSMakePoint(x, y)]; }

static void
basics(void)
{
    CALayer *l = fresh();
    PLAY("opacity from to", basic(@"opacity", @0, @1, nil, 1), l, @"opacity", -0.5, 0, 0.25, 0.999, 1, 2);
    PLAY("from only", basic(@"opacity", @0, nil, nil, 1), l, @"opacity", 0, 0.5);
    PLAY("to only", basic(@"opacity", nil, @0, nil, 1), l, @"opacity", 0, 0.5);
    PLAY("by only", basic(@"position.x", nil, nil, @10, 1), l, @"position", 0, 0.5);
    PLAY("from by", basic(@"position.x", @1, nil, @10, 1), l, @"position", 0, 0.5);
    PLAY("to by", basic(@"position.x", nil, @1, @10, 1), l, @"position", 0, 0.5);
    PLAY("nothing", basic(@"position.x", nil, nil, nil, 1), l, @"position", 0, 0.5);
    PLAY("position", basic(@"position", P(0, 0), P(100, 50), nil, 1), l, @"position", 0, 0.1, 0.5);
    PLAY("position y", basic(@"position.y", @0, @50, nil, 1), l, @"position", 0.5);
    PLAY("bounds", basic(@"bounds", nil, [NSValue valueWithRect:NSMakeRect(1, 2, 3, 4)], nil, 1), l, @"bounds", 0.5);
    PLAY("bounds size", basic(@"bounds.size", nil, [NSValue valueWithSize:NSMakeSize(0, 100)], nil, 1), l, @"bounds", 0.5);
    PLAY("width", basic(@"bounds.size.width", @0, @100, nil, 1), l, @"bounds", 0.5);
    PLAY("frame", basic(@"position", P(0, 0), P(100, 50), nil, 1), l, @"frame", 0.5);
    PLAY("rotation", basic(@"transform.rotation.z", @0, @(M_PI), nil, 1), l, @"transform", 0.25, 0.5);
    PLAY("rotation, read", basic(@"transform.rotation.z", @0, @1, nil, 1), l, @"transform.rotation.z", 0.25, 0.5);
    PLAY("scale", basic(@"transform.scale", @1, @3, nil, 1), l, @"transform", 0.5);
    PLAY("scale x", basic(@"transform.scale.x", @1, @3, nil, 1), l, @"transform", 0.5);
    PLAY("translation", basic(@"transform.translation", nil, [NSValue valueWithSize:NSMakeSize(10, 20)], nil, 1), l, @"transform", 0.5);
    PLAY("translation x", basic(@"transform.translation.x", nil, @10, nil, 1), l, @"transform", 0.5);
    PLAY("transform", basic(@"transform", nil, [NSValue valueWithCATransform3D:CATransform3DMakeScale(3, 2, 1)], nil, 1), l, @"transform", 0.5);
    PLAY("a turn", basic(@"transform", nil, [NSValue valueWithCATransform3D:CATransform3DMakeRotation(M_PI_2, 0, 0, 1)], nil, 1), l, @"transform", 0.5);
    CABasicAnimation *f = basic(@"transform", @0, @(M_PI_2), nil, 1);
    f.valueFunction = [CAValueFunction functionWithName:kCAValueFunctionRotateZ];
    PLAY("value function", f, l, @"transform", 0.5, 1);
    CGColorRef red = CGColorCreateGenericRGB(1, 0, 0, 1), blue = CGColorCreateGenericRGB(0, 0, 1, 0.5);
    PLAY("color", basic(@"backgroundColor", (__bridge id)red, (__bridge id)blue, nil, 1), l, @"backgroundColor", 0, 0.5, 0.75);
    CGColorRelease(red), CGColorRelease(blue);
    PLAY("hidden", basic(@"hidden", @NO, @YES, nil, 1), l, @"hidden", 0, 0.4, 0.6);
    PLAY("corner", basic(@"cornerRadius", @0, @8, nil, 1), l, @"cornerRadius", 0.5);
    PLAY("border", basic(@"borderWidth", @0, @8, nil, 1), l, @"borderWidth", 0.5);
    PLAY("shadow", basic(@"shadowOffset", [NSValue valueWithSize:NSMakeSize(0, 0)], [NSValue valueWithSize:NSMakeSize(4, 8)], nil, 1), l, @"shadowOffset", 0.5);
    PLAY("z", basic(@"zPosition", @0, @8, nil, 1), l, @"zPosition", 0.5);
    PLAY("a key of its own", basic(@"madeUp", @0, @8, nil, 1), l, @"madeUp", 0.5);
}

static void
timing(void)
{
    CALayer *l = fresh();
    CABasicAnimation *a = basic(@"position.x", @0, @100, nil, 1);
    for (NSString *m in @[ kCAFillModeForwards, kCAFillModeBackwards, kCAFillModeBoth, kCAFillModeRemoved ]) {
        a.fillMode = m;
        PLAY(m.UTF8String, a, l, @"position.x", -1, 0, 0.5, 1, 3);
    }
    a.fillMode = kCAFillModeBoth;
    a.repeatCount = 2.5;
    PLAY("repeats", a, l, @"position.x", 0.5, 1, 1.25, 2.4, 2.5, 3);
    a.cumulative = YES;
    PLAY("cumulative", a, l, @"position.x", 0.5, 1, 1.25, 2.4, 2.5, 3);
    a.cumulative = NO;
    a.autoreverses = YES;
    PLAY("and back", a, l, @"position.x", 0.5, 1, 1.25, 2, 2.4, 3.25, 5, 7);
    a.repeatCount = 0;
    PLAY("back once", a, l, @"position.x", 0.5, 1, 1.25, 2, 2.4);
    a.autoreverses = NO;
    a.repeatDuration = 1.75;
    PLAY("repeat duration", a, l, @"position.x", 0.5, 1, 1.25, 1.75, 2.4);
    a.repeatDuration = 0;
    a.speed = 2;
    PLAY("twice as fast", a, l, @"position.x", 0.1, 0.25, 0.5, 1);
    a.speed = -1;
    PLAY("backwards", a, l, @"position.x", 0.25, 0.5, 1);
    a.speed = 1;
    a.timeOffset = 0.25;
    PLAY("time offset", a, l, @"position.x", 0, 0.5, 0.75, 1);
    a.timeOffset = 0;
    a.fillMode = kCAFillModeRemoved;
    for (NSString *n in @[ kCAMediaTimingFunctionEaseIn, kCAMediaTimingFunctionEaseOut, kCAMediaTimingFunctionEaseInEaseOut, kCAMediaTimingFunctionDefault ]) {
        a.timingFunction = [CAMediaTimingFunction functionWithName:n];
        PLAY(n.UTF8String, a, l, @"position.x", 0.1, 0.5, 0.9);
    }
    a.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.3f:-0.5f:0.6f:1.6f];
    PLAY("overshoots", a, l, @"position.x", 0.1, 0.5, 0.9);
    a.timingFunction = nil;
    a.additive = YES;
    PLAY("additive", a, l, @"position.x", 0, 0.5);
    CABasicAnimation *t = basic(@"transform.rotation.z", @0, @1, nil, 1);
    t.additive = YES;
    PLAY("additive rotation", t, l, @"transform", 0.5);

    /* two at once, in the order they were added */
    CABasicAnimation *b = basic(@"position.x", @1000, @2000, nil, 1);
    b.beginTime = 10, b.removedOnCompletion = NO;
    [l addAnimation:b forKey:@"first"];
    PLAY("the later wins", basic(@"position.x", @0, @100, nil, 1), l, @"position.x", 0.5);
    a.additive = YES;
    PLAY("added to the first", a, l, @"position.x", 0.5);
    [l removeAllAnimations];

    /* a layer's own clock within its superlayer's */
    CALayer *inner = [CALayer layer];
    [l addSublayer:inner];
    l.speed = 2, l.timeOffset = 1, l.beginTime = 5;
    [CATransaction flush];
    at(0);
    printf("times: %.2f %.2f %.2f %.2f\n", [l convertTime:12 fromLayer:root], [l convertTime:12 toLayer:root], [inner convertTime:12 fromLayer:root],
           [root convertTime:1 fromLayer:inner]);
    printf("layer timing: %.1f %.1f %.1f %.1f %.1f %d %s %.1f\n", l.speed, l.timeOffset, l.beginTime, l.repeatCount, l.repeatDuration, l.autoreverses,
           l.fillMode.UTF8String, isinf(l.duration) ? -1 : l.duration);
}

static void
keyframes(void)
{
    CALayer *l = fresh();
    CAKeyframeAnimation *k = [CAKeyframeAnimation animationWithKeyPath:@"position.x"];
    k.duration = 1;
    k.values = @[ @0, @10, @100, @50 ];
    for (NSString *m in @[ kCAAnimationLinear, kCAAnimationDiscrete, kCAAnimationPaced, kCAAnimationCubic, kCAAnimationCubicPaced ]) {
        k.calculationMode = m;
        PLAY(m.UTF8String, k, l, @"position.x", 0, 0.1, 0.3, 0.5, 0.7, 0.9, 0.999);
    }
    k.calculationMode = kCAAnimationLinear;
    k.keyTimes = @[ @0, @0.5, @0.6, @1 ];
    PLAY("key times", k, l, @"position.x", 0.25, 0.55, 0.8);
    k.calculationMode = kCAAnimationDiscrete;
    k.keyTimes = @[ @0, @0.5, @0.6, @0.7, @1 ];
    PLAY("discrete times", k, l, @"position.x", 0.25, 0.55, 0.65, 0.8);
    k.calculationMode = kCAAnimationCubic;
    k.keyTimes = @[ @0, @0.5, @0.6, @1 ];
    k.tensionValues = @[ @0, @1, @-1, @0 ];
    PLAY("tension", k, l, @"position.x", 0.25, 0.55, 0.8);
    k.tensionValues = nil;
    k.calculationMode = kCAAnimationLinear;
    k.keyTimes = nil;
    CAMediaTimingFunction *in = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseIn];
    k.timingFunctions = @[ in, in, in ];
    PLAY("functions", k, l, @"position.x", 0.1, 0.5, 0.9);
    k.timingFunctions = nil;
    k.additive = YES;
    PLAY("additive", k, l, @"position.x", 0.1, 0.5);

    k = [CAKeyframeAnimation animationWithKeyPath:@"position"];
    k.duration = 1;
    k.values = @[ P(0, 0), P(30, 40), P(30, 140) ];
    PLAY("points", k, l, @"position", 0.25, 0.5, 0.75);
    k.calculationMode = kCAAnimationPaced;
    PLAY("points, paced", k, l, @"position", 0.25, 0.5, 0.75);

    CGMutablePathRef path = CGPathCreateMutable();
    CGPathMoveToPoint(path, NULL, 0, 0);
    CGPathAddLineToPoint(path, NULL, 100, 0);
    CGPathAddLineToPoint(path, NULL, 100, 50);
    k = [CAKeyframeAnimation animationWithKeyPath:@"position"];
    k.duration = 1;
    k.path = path;
    PLAY("path", k, l, @"position", 0, 0.25, 0.5, 0.75);
    k.calculationMode = kCAAnimationPaced;
    PLAY("path, paced", k, l, @"position", 0, 0.25, 0.5, 0.75);
    k.rotationMode = kCAAnimationRotateAuto;
    PLAY("path, turning", k, l, @"transform", 0.25, 0.9);
    CGPathRelease(path);

    CAAnimationGroup *g = [CAAnimationGroup animation];
    CABasicAnimation *x = basic(@"position.x", @0, @100, nil, 1), *y = basic(@"position.y", @0, @100, nil, 0.5);
    y.beginTime = 0.25;
    y.fillMode = kCAFillModeBackwards;
    g.animations = @[ x, y ];
    g.duration = 0.8;
    PLAY("group", g, l, @"position", 0, 0.2, 0.5, 0.79, 0.9);
    g.speed = 0.5;
    PLAY("slower group", g, l, @"position", 0.4, 1, 1.5, 1.7);

    CASpringAnimation *s = [CASpringAnimation animationWithKeyPath:@"position.x"];
    s.fromValue = @0, s.toValue = @100;
    s.duration = s.settlingDuration;
    PLAY("spring", s, l, @"position.x", 0.1, 0.25, 0.5, 1);
    s.damping = 20, s.initialVelocity = 5;
    PLAY("critical spring", s, l, @"position.x", 0.1, 0.25, 0.5, 1);
    s.damping = 40;
    PLAY("overdamped spring", s, l, @"position.x", 0.1, 0.25, 0.5, 1);
    s.allowsOverdamping = YES;
    PLAY("overdamped, allowed", s, l, @"position.x", 0.1, 0.25, 0.5, 1);
}

static NSMutableString *heard;

@interface Listener : NSObject <CAAnimationDelegate>
@property(copy) NSString *name;
@end
@implementation Listener
- (void)animationDidStart:(CAAnimation *)a { [heard appendFormat:@" %@+", self.name]; }
- (void)animationDidStop:(CAAnimation *)a finished:(BOOL)f { [heard appendFormat:@" %@%d", self.name, f]; }
@end

static void
hear(const char *what, double seconds)
{
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]];
    printf("%s:%s\n", what, heard.UTF8String);
    [heard setString:@""];
}

static CABasicAnimation *
heard_animation(NSString *name, double duration)
{
    CABasicAnimation *a = basic(@"opacity", @0, @1, nil, duration);
    Listener *l = [Listener new];
    l.name = name;
    a.delegate = l;
    return a;
}

static void
callbacks(void)
{
    heard = [NSMutableString string];
    root.speed = 1, root.timeOffset = 0;
    CALayer *l = fresh();
    [l addAnimation:heard_animation(@"a", 0.1) forKey:@"a"];
    hear("plays", 0.4);
    printf("keys %lu\n", l.animationKeys.count);
    CABasicAnimation *kept = heard_animation(@"kept", 0.1);
    kept.removedOnCompletion = NO;
    [l addAnimation:kept forKey:@"a"];
    hear("kept", 0.4);
    printf("keys %lu\n", l.animationKeys.count);
    [l removeAnimationForKey:@"a"];
    hear("removing the kept", 0.1);
    [l addAnimation:heard_animation(@"b", 5) forKey:@"a"];
    hear("starts", 0.1);
    [l removeAnimationForKey:@"a"];
    hear("removed", 0.1);
    [l addAnimation:heard_animation(@"c", 5) forKey:@"a"];
    hear("starts", 0.1);
    [l removeFromSuperlayer];
    hear("off the tree", 0.2);
    printf("keys %lu\n", l.animationKeys.count);

    CALayer *m = fresh();
    [CATransaction begin];
    [CATransaction setCompletionBlock:^{ [heard appendString:@" block"]; }];
    [m addAnimation:heard_animation(@"d", 0.15) forKey:@"a"];
    [CATransaction commit];
    hear("before the block", 0.05);
    hear("then", 0.4);
    [CATransaction begin];
    [CATransaction setCompletionBlock:^{ [heard appendString:@" empty"]; }];
    [CATransaction commit];
    hear("nothing to wait for", 0.05);

    CABasicAnimation *zero = heard_animation(@"e", 0);
    [CATransaction begin];
    [CATransaction setAnimationDuration:0.05];
    [m addAnimation:zero forKey:@"z"];
    printf("no duration: %.2f\n", [m animationForKey:@"z"].duration);
    [CATransaction commit];
    hear("plays", 0.3);
}

static void
describe(CALayer *l, NSString *key)
{
    CABasicAnimation *a = (id)[l animationForKey:key];
    if (![a isKindOfClass:[CABasicAnimation class]]) {
        printf("  %s: %s\n", key.UTF8String, a ? object_getClassName(a) : "none");
        return;
    }
    float c[2] = {-1, -1};
    [a.timingFunction getControlPointAtIndex:1 values:c];
    printf("  %s: %s %s from %s to %s by %s for %.2f %s %.2f\n", key.UTF8String, object_getClassName(a), a.keyPath.UTF8String, text(a.fromValue).UTF8String,
           text(a.toValue).UTF8String, text(a.byValue).UTF8String, a.duration, a.fillMode.UTF8String, c[0]);
}

@interface Quiet : NSObject <CALayerDelegate>
@end
@implementation Quiet
- (id<CAAction>)actionForLayer:(CALayer *)l forKey:(NSString *)key { return (id)[NSNull null]; }
@end

@interface Counting : CALayer
@property CGFloat level;
@end
@implementation Counting
@dynamic level;
+ (BOOL)needsDisplayForKey:(NSString *)key { return [key isEqualToString:@"level"] || [super needsDisplayForKey:key]; }
- (id<CAAction>)actionForKey:(NSString *)key
{
    if (![key isEqualToString:@"level"]) return [super actionForKey:key];
    CABasicAnimation *a = [CABasicAnimation animationWithKeyPath:key];
    a.fromValue = @(self.presentationLayer ? ((Counting *)self.presentationLayer).level : self.level);
    return a;
}
@end

static void
implicit(void)
{
    root.speed = 1, root.timeOffset = 0;
    [CATransaction flush];
    CALayer *l = fresh();
    printf("changes:\n");
    CGColorRef c = CGColorCreateGenericRGB(1, 0, 0, 1);
    l.opacity = 0.5f, l.position = CGPointMake(9, 9), l.bounds = CGRectMake(0, 0, 9, 9), l.backgroundColor = c, l.hidden = YES;
    l.transform = CATransform3DMakeScale(2, 2, 1), l.cornerRadius = 3, l.borderWidth = 2, l.borderColor = c, l.zPosition = 2;
    l.shadowOpacity = 1, l.shadowRadius = 9, l.shadowOffset = CGSizeMake(1, 1), l.shadowColor = c, l.anchorPoint = CGPointMake(0, 0);
    l.contentsRect = CGRectMake(0, 0, 0.5, 0.5), l.masksToBounds = YES, l.contentsGravity = kCAGravityCenter, l.name = @"name";
    l.sublayerTransform = CATransform3DMakeScale(2, 2, 1), l.doubleSided = NO, l.contentsScale = 2;
    CGColorRelease(c);
    for (NSString *k in [l.animationKeys sortedArrayUsingSelector:@selector(compare:)]) describe(l, k);
    [l removeAllAnimations];
    l.frame = CGRectMake(1, 2, 30, 40);
    printf("frame: %s\n", [[l.animationKeys sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@" "].UTF8String);
    [l removeAllAnimations];
    l.opacity = 0.5f;
    printf("the same value: %lu\n", l.animationKeys.count);
    [CATransaction begin];
    [CATransaction setAnimationDuration:3];
    [CATransaction setAnimationTimingFunction:[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseIn]];
    l.opacity = 0.25f;
    describe(l, @"opacity");
    [CATransaction commit];
    [l removeAllAnimations];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    l.opacity = 0.75f;
    [CATransaction commit];
    printf("no actions: %lu\n", l.animationKeys.count);
    Quiet *q = [Quiet new];
    l.delegate = q;
    l.opacity = 0.1f;
    printf("a quiet delegate: %lu\n", l.animationKeys.count);
    l.delegate = nil;
    l.actions = @{ @"opacity" : [NSNull null] };
    l.opacity = 0.2f;
    printf("a quiet action: %lu\n", l.animationKeys.count);
    l.actions = nil;
    CALayer *loose = [CALayer layer];
    loose.opacity = 0.2f;
    printf("a loose layer: %lu\n", loose.animationKeys.count);
    CALayer *late = [CALayer layer];
    [root addSublayer:late];
    late.opacity = 0.2f;
    printf("before it is committed: %lu\n", late.animationKeys.count);
    [l removeAllAnimations];
    [l addSublayer:[CALayer layer]];
    printf("a new sublayer: %s\n", [l.animationKeys componentsJoinedByString:@" "].UTF8String ?: "none");
    l.contents = [NSObject new];
    printf("contents: %s\n", [l.animationKeys componentsJoinedByString:@" "].UTF8String ?: "none");

    Counting *n = [Counting layer];
    n.bounds = CGRectMake(0, 0, 1, 1);
    [root addSublayer:n];
    [CATransaction flush];
    n.level = 4;
    describe(n, @"level");
    CALayer *p = n.presentationLayer;
    printf("presentation: %s, its model %d, its own %d, superlayer %d, sublayers %lu of %lu\n", object_getClassName(p), p.modelLayer == n,
           p.presentationLayer == p, p.superlayer.modelLayer == root, root.presentationLayer.sublayers.count, root.sublayers.count);
}

int
main(void)
{
    @autoreleasepool {
        CGLPixelFormatAttribute wanted[] = {kCGLPFAColorSize, 32, 0};
        CGLPixelFormatObj format = NULL;
        CGLContextObj context = NULL;
        GLint n = 0;
        if (CGLChoosePixelFormat(wanted, &format, &n) || CGLCreateContext(format, NULL, &context)) return 2;
        CARenderer *renderer = [CARenderer rendererWithCGLContext:context options:nil];
        root = [CALayer layer];
        root.bounds = CGRectMake(0, 0, 100, 100);
        renderer.layer = root;
        renderer.bounds = root.bounds;
        [CATransaction flush];
        root.speed = 0;
        at(0);
        basics();
        timing();
        keyframes();
        implicit();
        callbacks();
        renderer.layer = nil;
    }
    return 0;
}
