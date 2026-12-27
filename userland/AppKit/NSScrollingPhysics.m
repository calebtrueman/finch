/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * How scrolling moves: the stretch past an edge, the coast after a flick and the choice of one axis,
 * as measured from Apple's (finch-scrollerimp-test).
 */
#import <AppKit/AppKit.h>

#define EXPORT __attribute__((visibility("default")))

/* A pull of 20 past the edge moves the content by 1. */
EXPORT CGFloat _NSElasticDeltaForReboundDelta(CGFloat delta) { return delta / 20; }
EXPORT CGFloat _NSReboundDeltaForElasticDelta(CGFloat delta) { return delta * 20; }

/* How far past the edge the content still is, let go (or arriving with a velocity) `time` ago. */
EXPORT CGFloat
_NSElasticDeltaForTimeDelta(CGFloat position, CGFloat velocity, CGFloat time)
{
    return (position - velocity * time * 0.31) * exp(-time * 12.5);
}

/* The coast: the speed falls with the cube of the time left, so the way is a quartic. A speed v lasts
   (v / 4000)^(1/3) seconds and goes a quarter of v times that. */
@interface _NSScrollingMomentumCalculator : NSObject
@property (nonatomic) NSPoint destinationOrigin;
@property (readonly) NSTimeInterval durationUntilStop;
@end

@implementation _NSScrollingMomentumCalculator {
    NSPoint _origin, _velocity, _end;  /* (_end is where the coast ends, past the edge or not) */
    NSPoint _least, _most;             /* the origins in the document */
    NSTimeInterval _coast;
    BOOL _bounces;
}

- (instancetype)initWithInitialOrigin:(NSPoint)origin velocity:(NSPoint)velocity documentFrame:(NSRect)document
             constrainedClippingOrigin:(NSPoint)constrained clippingSize:(NSSize)clip tolerance:(NSSize)tolerance
{
    if ((self = [super init])) {
        _origin = origin;
        _velocity = velocity;
        _least = document.origin;
        _most = NSMakePoint(MAX(_least.x, NSMaxX(document) - clip.width), MAX(_least.y, NSMaxY(document) - clip.height));
        /* each axis goes as far as its own speed takes it, both in the time the whole way takes */
        double x = velocity.x * cbrt(fabs(velocity.x) / 4000) / 4, y = velocity.y * cbrt(fabs(velocity.y) / 4000) / 4;
        _coast = pow(hypot(x, y) / 1000, 0.25);
        _end = NSMakePoint(origin.x + x, origin.y + y);
        _destinationOrigin = NSMakePoint(MAX(_least.x, MIN(_most.x, _end.x)), MAX(_least.y, MIN(_most.y, _end.y)));
        _bounces = YES;
    }
    return self;
}

/* The coast to a chosen place: from the speed it starts with when that is enough, or from as much as it takes. */
- (void)calculateToReachDestination
{
    double way = hypot(_destinationOrigin.x - _origin.x, _destinationOrigin.y - _origin.y);
    double speed = hypot(_velocity.x, _velocity.y), natural = pow(way / 1000, 0.25);
    _end = _destinationOrigin;
    _coast = speed > 0 ? MIN(natural, 4 * way / speed) : natural;
    _bounces = NO;
}

/* When the coast passes `edge` along one axis, and how fast then; false when it doesn't. */
static bool
crossing(double from, double to, double edge, double coast, double *when, double *speed)
{
    if (to == from || (edge - from) / (to - from) >= 1 || (edge - from) / (to - from) < 0 || coast <= 0)
        return false;
    double left = pow(1 - (edge - from) / (to - from), 0.25); /* the part of the coast's time left */
    *when = coast * (1 - left);
    *speed = 4 * (to - from) / coast * left * left * left;
    return true;
}

- (double)_along:(double)from to:(double)to least:(double)least most:(double)most at:(NSTimeInterval)t
{
    double when, speed, edge = to < least ? least : most;
    if (_bounces && (to < least || to > most) && crossing(from, to, edge, _coast, &when, &speed) && t > when)
        return edge - _NSElasticDeltaForTimeDelta(0, speed, t - when);
    double left = _coast > 0 ? MAX(0, 1 - t / _coast) : 0;
    return from + (to - from) * (1 - left * left * left * left);
}

- (NSPoint)positionAfterDuration:(NSTimeInterval)t
{
    return NSMakePoint([self _along:_origin.x to:_end.x least:_least.x most:_most.x at:t],
                       [self _along:_origin.y to:_end.y least:_least.y most:_most.y at:t]);
}

/* (bouncing, until it's within half a point of the edge) */
- (NSTimeInterval)_durationFrom:(double)from to:(double)to least:(double)least most:(double)most
{
    double when, speed, edge = to < least ? least : most;
    if (!_bounces || (to >= least && to <= most) || !crossing(from, to, edge, _coast, &when, &speed))
        return _coast;
    double t = 0.08; /* (where the bounce is farthest out) */
    while (t < 5 && fabs(_NSElasticDeltaForTimeDelta(0, speed, t)) > 0.5)
        t += 0.001;
    return when + t;
}

- (NSTimeInterval)durationUntilStop
{
    return MAX([self _durationFrom:_origin.x to:_end.x least:_least.x most:_most.x] * (_end.x != _origin.x),
               [self _durationFrom:_origin.y to:_end.y least:_least.y most:_most.y] * (_end.y != _origin.y));
}

@end

/* Wheel movements kept to the axis they mostly go along, with their velocity smoothed. */
@interface _NSScrollingPredominantAxisFilter : NSObject
@end

@implementation _NSScrollingPredominantAxisFilter {
    NSTimeInterval _last;
    NSPoint _velocity;
    BOOL _moving; /* there's a velocity to smooth */
}

- (void)filterInputDelta:(NSPoint)delta timestamp:(NSTimeInterval)now outputDelta:(NSPoint *)output velocity:(NSPoint *)velocity
{
    if (fabs(delta.x) > fabs(delta.y))
        delta.y = 0;
    else
        delta.x = 0;
    NSTimeInterval gap = now - _last;
    if (_last == 0 || gap > 0.2) {
        _velocity = NSZeroPoint;
        _moving = NO;
    } else if (gap > 0) {
        double fresh = _moving ? 0.8 : 1;
        _velocity.x = _velocity.x * (1 - fresh) + delta.x / gap * fresh;
        _velocity.y = _velocity.y * (1 - fresh) + delta.y / gap * fresh;
        _moving = YES;
    }
    _last = now;
    if (output)
        *output = delta;
    if (velocity)
        *velocity = _velocity;
}

- (void)reset
{
    _last = 0;
    _velocity = NSZeroPoint;
    _moving = NO;
}

@end
