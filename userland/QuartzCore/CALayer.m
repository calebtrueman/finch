/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * CALayer: Core Animation's layer tree, its geometry, and its rendering.
 *
 * Geometry is as Core Animation's: a layer's frame is its bounds, placed so
 * the anchor point sits at the position in the superlayer, through the
 * transform (its affine part, for frames and conversions). Rendering is
 * -renderInContext:, through CoreGraphics: background, contents (with its
 * gravity), the layer's own drawing, sublayers by zPosition, border, with
 * corner masking, opacity and shadow. That draws the model's values, as
 * Core Animation's does; what a screen shows is drawn by FinchCALayerDraw,
 * where a layer that is animated draws as its presentation (CAPlay.m has the
 * clock, CAValues.m the values).
 */
#import "CAPlay_Finch.h"
#import <objc/runtime.h>
#include <ctype.h>
#include <dlfcn.h>
#include <pthread.h>

/* NSImage, which is AppKit's: asked for through this, without linking AppKit. */
@interface NSObject (FinchContentsImage)
- (CGImageRef)CGImageForProposedRect:(CGRect *)rect context:(id)context hints:(NSDictionary *)hints;
@end

/* Finch has no render server: a framework that shows layers (AppKit) learns of changes that
   need a redraw through this, and finds the view to redisplay. */
__attribute__((visibility("default"))) void (*FinchCALayerDidChange)(CALayer *layer);

/* (while this thread makes layers from another process's description, which nobody watches) */
_Thread_local BOOL FinchLayersUnwatched;

static void stamp(CALayer *layer); /* (below, where the class is) */

static void
changed(CALayer *layer)
{
    if (FinchLayersUnwatched)
        return;
    stamp(layer);
    FinchContextLayerChanged(layer);
    if (FinchCALayerDidChange && [layer modelLayer] == layer)
        FinchCALayerDidChange(layer);
}

@interface CALayer (FinchPrivate)
- (void)_finchWillChange:(NSString *)key;
- (void)_finchDrawContents:(id)contents in:(CGContextRef)cg;
- (void)_finchDrawSublayers:(CGContextRef)cg after:(CFTimeInterval)delay;
- (void)_finchRenderInContext:(CGContextRef)cg;
- (void)_finchRenderUnfilteredInContext:(CGContextRef)cg;
- (void)_finchDrawContent:(CGContextRef)cg;
- (void)_finchSetFilter:(id)f forKey:(NSString *)key;
@end

@interface CAFilter : NSObject
+ (instancetype)filterWithType:(NSString *)type;
@end
/* CAFilterDrawing.m */
extern void FinchCADrawFiltered(CGContextRef cg, NSArray *filters, id compositing, CGFloat alpha, void (^draw)(CGContextRef));

void FinchLayerDrawContentsImage(CALayer *layer, CGContextRef cg, CGRect r, CGImageRef image); /* CAPrivate2.m */

@interface CALayer (FinchSwiftUIProperties)
- (BOOL)allowsHitTesting; /* CAPrivate2.m */
@end

static void
set_color(CGColorRef *slot, CGColorRef c)
{
    CGColorRetain(c);
    CGColorRelease(*slot);
    *slot = c;
}

@implementation CALayer {
    CGRect _bounds;
    CGPoint _position, _anchorPoint;
    CGFloat _zPosition, _anchorPointZ;
    CATransform3D _transform, _sublayerTransform;
    CALayer *_superlayer;  /* not retained */
    NSMutableArray<CALayer *> *_sublayers;
    CALayer *_mask;
    id _contents;
    IOSurfaceRef _inUse; /* the surface it shows as of the last commit */
    CGRect _contentsRect, _contentsCenter;
    CALayerContentsGravity _contentsGravity;
    CALayerContentsFilter _minFilter, _magFilter;
    CGFloat _contentsScale, _rasterizationScale;
    float _opacity, _shadowOpacity;
    CGColorRef _backgroundColor, _borderColor, _shadowColor;
    CGFloat _borderWidth, _cornerRadius, _shadowRadius;
    CGSize _shadowOffset;
    CGPathRef _shadowPath;
    CACornerMask _maskedCorners;
    CAEdgeAntialiasingMask _edgeMask;
    id<CALayerDelegate> _delegate;  /* not retained */
    NSString *_name;
    NSDictionary *_actions, *_style;
    NSMutableDictionary *_values;  /* KVC keys of the app's own */
    NSMutableDictionary<NSString *, CAAnimation *> *_animations;
    NSMutableArray<NSString *> *_animationKeys;
    CAAutoresizingMask _autoresizingMask;
    id<CALayoutManager> _layoutManager;
    NSMutableArray *_constraints;
    CALayer *_model;       /* a presentation layer's, retained */
    CALayer *_masked;      /* the layer this one masks, not retained */
    uint64_t _stamp;
    NSMutableDictionary<NSString *, id> *_shown;   /* values changed since the last commit, as they were (NSNull: nil) */
    FinchTiming _timing, _committedTiming;
    BOOL _autoreverses;
    CAMediaTimingFillMode _fillMode;
    NSArray<CALayer *> *_shownSublayers; /* the sublayers before they changed since the last commit, or nil */
    CALayer *_shownMask;
    CATransition *_transition; /* the one a presentation layer is in, and how far */
    CGFloat _transitionAmount;
    id _fadeFrom;          /* contents a presentation layer fades from, and how far it is */
    CGFloat _fade;
    struct {
        unsigned hidden : 1;
        unsigned masksToBounds : 1;
        unsigned doubleSided : 1;
        unsigned geometryFlipped : 1;
        unsigned opaque : 1;
        unsigned needsDisplay : 1;
        unsigned needsLayout : 1;
        unsigned needsDisplayOnBoundsChange : 1;
        unsigned drawsAsynchronously : 1;
        unsigned shouldRasterize : 1;
        unsigned allowsEdgeAntialiasing : 1;
        unsigned allowsGroupOpacity : 1;
        unsigned committed : 1;   /* in a tree that shows, as of the last commit */
        unsigned modified : 1;    /* has presentation modifiers (CAWebKit.m) */
        unsigned maskChanged : 1; /* (_shownMask is what it was) */
        unsigned ownTiming : 1;   /* plays by the absolute time, not its superlayer's */
        unsigned viewFlipped : 1; /* the layer of a flipped view, which draws it with y down already (AppKit) */
    } _f;
}

+ (instancetype)layer
{
    return [[[self alloc] init] autorelease];
}

+ (CGFloat)cornerCurveExpansionFactor:(CALayerCornerCurve)curve
{
    return [curve isEqualToString:kCACornerCurveContinuous] ? 1.528665 : 1.0;
}

- (instancetype)init
{
    self = [super init];
    if (self) {
        _anchorPoint = CGPointMake(0.5, 0.5);
        _transform = CATransform3DIdentity;
        _sublayerTransform = CATransform3DIdentity;
        _contentsRect = CGRectMake(0, 0, 1, 1);
        _contentsCenter = CGRectMake(0, 0, 1, 1);
        _contentsGravity = [kCAGravityResize copy];
        _minFilter = [kCAFilterLinear copy];
        _magFilter = [kCAFilterLinear copy];
        _contentsScale = 1;
        _rasterizationScale = 1;
        _opacity = 1;
        _shadowOffset = CGSizeMake(0, -3);
        _shadowRadius = 3;
        _borderColor = CGColorCreateSRGB(0, 0, 0, 1);
        _shadowColor = CGColorCreateSRGB(0, 0, 0, 1);
        _maskedCorners = kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner | kCALayerMinXMaxYCorner | kCALayerMaxXMaxYCorner;
        _edgeMask = kCALayerLeftEdge | kCALayerRightEdge | kCALayerBottomEdge | kCALayerTopEdge;
        _f.doubleSided = YES;
        _f.allowsGroupOpacity = YES;
        _timing.speed = 1;
        _timing.duration = INFINITY;
        _committedTiming = _timing;
        _fillMode = [kCAFillModeRemoved copy];
    }
    return self;
}

/* The instance variables a class of QuartzCore's or AVFoundation's own adds to a layer, copied: what a
   presentation layer needs to draw as its model does. Objects are retained. */
static void
copy_ivars(Class cls, id from, id to)
{
    unsigned count = 0;
    Ivar *ivars = class_copyIvarList(cls, &count);
    for (unsigned i = 0; i < count; i++) {
        const char *type = ivar_getTypeEncoding(ivars[i]);
        ptrdiff_t at = ivar_getOffset(ivars[i]);
        NSUInteger size = 0;
        if (!type || !*type)
            continue;
        NSGetSizeAndAlignment(type, &size, NULL);
        void *a = (char *)from + at, *b = (char *)to + at;
        BOOL cf = !strncmp(type, "^{CG", 4) || (!strcmp(type, "^v") && !strcmp(ivar_getName(ivars[i]), "_font"));
        if (type[0] == '@' || cf) {
            CFTypeRef v = *(CFTypeRef *)a, old = *(CFTypeRef *)b;
            if (v)
                CFRetain(v);
            *(CFTypeRef *)b = v;
            if (old)
                CFRelease(old);
        } else if (type[0] != '^') {
            memcpy(b, a, size);
        }
    }
    free(ivars);
}

/* A copy of another layer's own values: what -presentationLayer starts from. */
- (instancetype)initWithLayer:(id)other
{
    self = [self init];
    if (self && [other isKindOfClass:[CALayer class]]) {
        CALayer *o = other;
        _bounds = o->_bounds;
        _position = o->_position;
        _anchorPoint = o->_anchorPoint;
        _anchorPointZ = o->_anchorPointZ;
        _zPosition = o->_zPosition;
        _transform = o->_transform;
        _sublayerTransform = o->_sublayerTransform;
        _contentsRect = o->_contentsRect;
        _contentsCenter = o->_contentsCenter;
        _contentsScale = o->_contentsScale;
        _rasterizationScale = o->_rasterizationScale;
        _opacity = o->_opacity;
        _shadowOpacity = o->_shadowOpacity;
        _shadowRadius = o->_shadowRadius;
        _shadowOffset = o->_shadowOffset;
        _borderWidth = o->_borderWidth;
        _cornerRadius = o->_cornerRadius;
        _maskedCorners = o->_maskedCorners;
        _edgeMask = o->_edgeMask;
        _delegate = o->_delegate;
        _autoresizingMask = o->_autoresizingMask;
        _timing = o->_timing;
        _autoreverses = o->_autoreverses;
        _f = o->_f;
        _f.committed = NO;
        set_color(&_backgroundColor, o->_backgroundColor);
        set_color(&_borderColor, o->_borderColor);
        set_color(&_shadowColor, o->_shadowColor);
        CGPathRetain(o->_shadowPath);
        _shadowPath = o->_shadowPath;
        [_contentsGravity release], _contentsGravity = [o->_contentsGravity copy];
        [_minFilter release], _minFilter = [o->_minFilter copy];
        [_magFilter release], _magFilter = [o->_magFilter copy];
        [_fillMode release], _fillMode = [o->_fillMode copy];
        _contents = [o->_contents retain];
        _name = [o->_name copy];
        _style = [o->_style copy];
        _actions = [o->_actions copy];
        _values = [o->_values mutableCopy];
        for (Class c = [o class]; c && c != [CALayer class]; c = class_getSuperclass(c)) {
            const char *image = class_getImageName(c);
            if (image && [self isKindOfClass:c] && (strstr(image, "/QuartzCore.framework/") || strstr(image, "/AVFoundation.framework/")))
                copy_ivars(c, o, self);
        }
    }
    return self;
}

- (instancetype)initWithCoder:(NSCoder *)coder
{
    self = [self init];
    if (self) {
        if ([coder containsValueForKey:@"bounds"])
            _bounds = NSRectToCGRect([coder decodeRectForKey:@"bounds"]);
        if ([coder containsValueForKey:@"position"])
            _position = NSPointToCGPoint([coder decodePointForKey:@"position"]);
        _name = [[coder decodeObjectForKey:@"name"] copy];
        for (CALayer *s in [coder decodeObjectForKey:@"sublayers"])
            [self addSublayer:s];
    }
    return self;
}

- (void)encodeWithCoder:(NSCoder *)coder
{
    [coder encodeRect:NSRectFromCGRect(_bounds) forKey:@"bounds"];
    [coder encodePoint:NSPointFromCGPoint(_position) forKey:@"position"];
    if (_name)
        [coder encodeObject:_name forKey:@"name"];
    if ([_sublayers count])
        [coder encodeObject:_sublayers forKey:@"sublayers"];
}

+ (BOOL)supportsSecureCoding { return YES; }

- (void)dealloc
{
    for (CALayer *s in _sublayers)
        s->_superlayer = nil;
    if (_mask && _mask->_masked == self)
        _mask->_masked = nil;
    [_model release];
    [_shown release];
    [_fillMode release];
    [_fadeFrom release];
    [_shownSublayers release];
    [_shownMask release];
    [_transition release];
    [_sublayers release];
    [_mask release];
    [_contents release];
    if (_inUse) {
        IOSurfaceDecrementUseCount(_inUse);
        CFRelease(_inUse);
    }
    [_contentsGravity release];
    [_minFilter release];
    [_magFilter release];
    CGColorRelease(_backgroundColor);
    CGColorRelease(_borderColor);
    CGColorRelease(_shadowColor);
    CGPathRelease(_shadowPath);
    [_name release];
    [_actions release];
    [_style release];
    [_values release];
    [_animations release];
    [_animationKeys release];
    [_constraints release];
    [super dealloc];
}

- (NSString *)description
{
    return [NSString stringWithFormat:@"<%@:%p; position = CGPoint (%g %g); bounds = CGRect (%g %g; %g %g)>",
                                      [self class], self, _position.x, _position.y, _bounds.origin.x,
                                      _bounds.origin.y, _bounds.size.width, _bounds.size.height];
}

#pragma mark Defaults and KVC

+ (id)defaultValueForKey:(NSString *)key
{
    static NSDictionary *d;
    if (!d)
        d = [@{
            @"opacity" : @1.0f, @"anchorPoint" : [NSValue valueWithPoint:NSMakePoint(0.5, 0.5)],
            @"contentsScale" : @1.0, @"shadowRadius" : @3.0,
            @"shadowOffset" : [NSValue valueWithSize:NSMakeSize(0, -3)], @"doubleSided" : @YES,
            @"contentsGravity" : kCAGravityResize, @"preferredDynamicRange" : @"standard",
            @"toneMapMode" : @"automatic",
        } retain];
    return d[key];
}

+ (BOOL)needsDisplayForKey:(NSString *)key { return NO; }

/* As Core Animation's: a subclass's @dynamic properties get accessors on first use, their
   values kept with the layer's other values (any key may be set), a change redisplaying
   the layer when +needsDisplayForKey: says so. */
static objc_property_t
dynamic_property(Class cls, SEL sel, BOOL *setter, NSString **key)
{
    const char *name = sel_getName(sel);
    size_t n = strlen(name);
    *setter = n > 4 && !strncmp(name, "set", 3) && name[n - 1] == ':' && strchr(name, ':') == name + n - 1;
    char prop[256];
    if (*setter) {
        if (n - 4 >= sizeof prop)
            return NULL;
        memcpy(prop, name + 3, n - 4);
        prop[n - 4] = 0;
        prop[0] = (char)tolower(prop[0]);
    } else {
        if (strchr(name, ':') || n >= sizeof prop)
            return NULL;
        strcpy(prop, name);
    }
    for (Class c = cls; c && c != [CALayer class]; c = class_getSuperclass(c)) {
        unsigned count = 0;
        objc_property_t *props = class_copyPropertyList(c, &count);
        objc_property_t found = NULL;
        for (unsigned i = 0; i < count && !found; i++) {
            const char *pn = property_getName(props[i]);
            char *custom = property_copyAttributeValue(props[i], *setter ? "S" : "G");
            BOOL match = custom ? !strcmp(custom, name) : !strcmp(pn, prop);
            free(custom);
            char *dyn = property_copyAttributeValue(props[i], "D");
            if (match && dyn) {
                found = props[i];
                *key = [NSString stringWithUTF8String:pn];
            }
            free(dyn);
        }
        free(props);
        if (found)
            return found;
    }
    return NULL;
}

+ (BOOL)resolveInstanceMethod:(SEL)sel
{
    BOOL setter;
    NSString *key = nil;
    objc_property_t p = dynamic_property(self, sel, &setter, &key);
    if (!p)
        return [super resolveInstanceMethod:sel];
    char *t = property_copyAttributeValue(p, "T");
    char type = t ? t[0] : '@';
    BOOL isRect = t && !strncmp(t, "{CGRect=", 8), isPoint = t && !strncmp(t, "{CGPoint=", 9), isSize = t && !strncmp(t, "{CGSize=", 8);
    BOOL isTransform = t && !strncmp(t, "{CATransform3D=", 15);
    free(t);
    key = [key copy];
    Class cls = self;
    void (^changed)(CALayer *) = ^(CALayer *layer) {
        if ([[layer class] needsDisplayForKey:key])
            [layer setNeedsDisplay];
    };
    id block = nil;
    char types[64];
    switch (type) {
    case '@':
    case '^': /* CGColorRef, CGPathRef, CGImageRef: kept as objects */
    case '#':
        if (setter) {
            block = ^(CALayer *layer, id v) {
                [layer setValue:v forUndefinedKey:key];
                changed(layer);
            };
            snprintf(types, sizeof types, "v@:@");
        } else {
            block = ^id(CALayer *layer) { return [layer valueForUndefinedKey:key]; };
            snprintf(types, sizeof types, "@@:");
        }
        break;
    case 'B':
    case 'c':
    case 'C':
        if (setter) {
            block = ^(CALayer *layer, BOOL v) {
                [layer setValue:@(v) forUndefinedKey:key];
                changed(layer);
            };
            snprintf(types, sizeof types, "v@:B");
        } else {
            block = ^BOOL(CALayer *layer) { return [[layer valueForUndefinedKey:key] boolValue]; };
            snprintf(types, sizeof types, "B@:");
        }
        break;
    case 'd':
    case 'f':
        if (type == 'f') {
            if (setter) {
                block = ^(CALayer *layer, float v) {
                    [layer setValue:@(v) forUndefinedKey:key];
                    changed(layer);
                };
                snprintf(types, sizeof types, "v@:f");
            } else {
                block = ^float(CALayer *layer) { return [[layer valueForUndefinedKey:key] floatValue]; };
                snprintf(types, sizeof types, "f@:");
            }
        } else if (setter) {
            block = ^(CALayer *layer, double v) {
                [layer setValue:@(v) forUndefinedKey:key];
                changed(layer);
            };
            snprintf(types, sizeof types, "v@:d");
        } else {
            block = ^double(CALayer *layer) { return [[layer valueForUndefinedKey:key] doubleValue]; };
            snprintf(types, sizeof types, "d@:");
        }
        break;
    case 'q':
    case 'Q':
    case 'i':
    case 'I':
    case 'l':
    case 'L':
        if (setter) {
            block = ^(CALayer *layer, long long v) {
                [layer setValue:@(v) forUndefinedKey:key];
                changed(layer);
            };
            snprintf(types, sizeof types, "v@:q");
        } else {
            block = ^long long(CALayer *layer) { return [[layer valueForUndefinedKey:key] longLongValue]; };
            snprintf(types, sizeof types, "q@:");
        }
        break;
    case '{':
        if (isRect) {
            block = setter ? (id) ^ (CALayer * layer, CGRect v) {
                [layer setValue:[NSValue valueWithBytes:&v objCType:@encode(CGRect)] forUndefinedKey:key];
                changed(layer);
            } : (id) ^ CGRect(CALayer * layer) {
                CGRect r = CGRectZero;
                [[layer valueForUndefinedKey:key] getValue:&r];
                return r;
            };
            snprintf(types, sizeof types, setter ? "v@:%s" : "%s@:", @encode(CGRect));
        } else if (isPoint || isSize) {
            block = setter ? (id) ^ (CALayer * layer, CGPoint v) {
                [layer setValue:[NSValue valueWithBytes:&v objCType:@encode(CGPoint)] forUndefinedKey:key];
                changed(layer);
            } : (id) ^ CGPoint(CALayer * layer) {
                CGPoint pt = CGPointZero;
                [[layer valueForUndefinedKey:key] getValue:&pt];
                return pt;
            };
            snprintf(types, sizeof types, setter ? "v@:%s" : "%s@:", @encode(CGPoint));
        } else if (isTransform) {
            block = setter ? (id) ^ (CALayer * layer, CATransform3D v) {
                [layer setValue:[NSValue valueWithCATransform3D:v] forUndefinedKey:key];
                changed(layer);
            } : (id) ^ CATransform3D(CALayer * layer) {
                NSValue *v = [layer valueForUndefinedKey:key];
                return v ? [v CATransform3DValue] : CATransform3DIdentity;
            };
            snprintf(types, sizeof types, setter ? "v@:%s" : "%s@:", @encode(CATransform3D));
        }
        break;
    }
    if (!block)
        return [super resolveInstanceMethod:sel];
    class_addMethod(cls, sel, imp_implementationWithBlock(block), types);
    return YES;
}
- (BOOL)shouldArchiveValueForKey:(NSString *)key { return YES; }

/* As Core Animation's: any key may be set and read back. */
- (void)setValue:(id)value forUndefinedKey:(NSString *)key
{
    if (_f.committed && value != _values[key] && ![value isEqual:_values[key]])
        [self _finchWillChange:key];
    if (!_values)
        _values = [[NSMutableDictionary alloc] init];
    if (value)
        _values[key] = value;
    else
        [_values removeObjectForKey:key];
}

- (id)valueForUndefinedKey:(NSString *)key
{
    id v = _values[key];
    return v ?: [[self class] defaultValueForKey:key];
}

/* As Core Animation's: a CGColor, CGPath or CGImage property is an object by its key, and key
   paths go into points, sizes, rectangles and transforms. */
static BOOL
is_cf_property(id layer, SEL getter)
{
    Method m = class_getInstanceMethod(object_getClass(layer), getter);
    const char *type = m ? method_getTypeEncoding(m) : NULL;
    return type && !strncmp(type, "^{CG", 4);
}

- (id)valueForKey:(NSString *)key
{
    SEL getter = NSSelectorFromString(key);
    if (is_cf_property(self, getter))
        return ((id (*)(id, SEL))[self methodForSelector:getter])(self, getter);
    return [super valueForKey:key];
}

- (void)setValue:(id)value forKey:(NSString *)key
{
    if ([key length] && is_cf_property(self, NSSelectorFromString(key))) {
        SEL setter = NSSelectorFromString([NSString stringWithFormat:@"set%@%@:", [[key substringToIndex:1] uppercaseString], [key substringFromIndex:1]]);
        if ([self respondsToSelector:setter]) {
            ((void (*)(id, SEL, id))[self methodForSelector:setter])(self, setter, value);
            return;
        }
    }
    [super setValue:value forKey:key];
}

- (id)valueForKeyPath:(NSString *)path
{
    NSRange dot = [path rangeOfString:@"."];
    if (dot.location != NSNotFound) {
        id whole = [self valueForKey:[path substringToIndex:dot.location]];
        id part = FinchValuePart(whole, [path substringFromIndex:NSMaxRange(dot)]);
        if (part)
            return part;
    }
    return [super valueForKeyPath:path];
}

- (void)setValue:(id)value forKeyPath:(NSString *)path
{
    NSRange dot = [path rangeOfString:@"."];
    if (dot.location != NSNotFound) {
        NSString *key = [path substringToIndex:dot.location];
        id whole = FinchValueBySettingPart([self valueForKey:key], [path substringFromIndex:NSMaxRange(dot)], value);
        if (whole) {
            [self setValue:whole forKey:key];
            return;
        }
    }
    [super setValue:value forKeyPath:path];
}

#pragma mark Geometry

- (CGRect)bounds { return _bounds; }

- (void)setBounds:(CGRect)bounds
{
    BOOL resized = !CGSizeEqualToSize(bounds.size, _bounds.size);
    CGSize old = _bounds.size;
    if (CGRectEqualToRect(bounds, _bounds))
        return;
    [self _finchWillChange:@"bounds"];
    _bounds = bounds;
    if (resized) {
        if (_f.needsDisplayOnBoundsChange)
            [self setNeedsDisplay];
        [self setNeedsLayout];
        for (CALayer *s in [[_sublayers copy] autorelease])
            [s resizeWithOldSuperlayerSize:old];
    }
}

- (CGPoint)position { return _position; }
- (void)setPosition:(CGPoint)p {
    if (CGPointEqualToPoint(p, _position))
        return;
    [self _finchWillChange:@"position"];
    _position = p;
    changed(self);
}
- (CGPoint)anchorPoint { return _anchorPoint; }
- (void)setAnchorPoint:(CGPoint)p {
    if (CGPointEqualToPoint(p, _anchorPoint))
        return;
    [self _finchWillChange:@"anchorPoint"];
    _anchorPoint = p;
    changed(self);
}
- (CGFloat)zPosition { return _zPosition; }
- (void)setZPosition:(CGFloat)z {
    if (z == _zPosition)
        return;
    [self _finchWillChange:@"zPosition"];
    _zPosition = z;
    changed(self);
}
- (CGFloat)anchorPointZ { return _anchorPointZ; }
- (void)setAnchorPointZ:(CGFloat)z {
    if (z == _anchorPointZ)
        return;
    [self _finchWillChange:@"anchorPointZ"];
    _anchorPointZ = z;
    changed(self);
}
- (CATransform3D)transform { return _transform; }
- (void)setTransform:(CATransform3D)t {
    if (CATransform3DEqualToTransform(t, _transform))
        return;
    [self _finchWillChange:@"transform"];
    _transform = t;
    changed(self);
}
- (CATransform3D)sublayerTransform { return _sublayerTransform; }
- (void)setSublayerTransform:(CATransform3D)t {
    if (CATransform3DEqualToTransform(t, _sublayerTransform))
        return;
    [self _finchWillChange:@"sublayerTransform"];
    _sublayerTransform = t;
    changed(self);
}
- (CGAffineTransform)affineTransform { return CATransform3DGetAffineTransform(_transform); }
- (void)setAffineTransform:(CGAffineTransform)m { [self setTransform:CATransform3DMakeAffineTransform(m)]; }

/* From this layer's coordinates to its superlayer's (the affine part of the transform). */
static CGAffineTransform
to_parent(CALayer *l, CALayer *parent)
{
    CGFloat ax = l->_bounds.size.width * l->_anchorPoint.x, ay = l->_bounds.size.height * l->_anchorPoint.y;
    CGAffineTransform t = CGAffineTransformMakeTranslation(-l->_bounds.origin.x - ax, -l->_bounds.origin.y - ay);
    t = CGAffineTransformConcat(t, CATransform3DGetAffineTransform(l->_transform));
    t = CGAffineTransformConcat(t, CGAffineTransformMakeTranslation(l->_position.x, l->_position.y));
    if (parent && !CATransform3DIsIdentity(parent->_sublayerTransform)) {
        CALayer *s = parent;
        CGFloat sx = s->_bounds.origin.x + s->_bounds.size.width * s->_anchorPoint.x;
        CGFloat sy = s->_bounds.origin.y + s->_bounds.size.height * s->_anchorPoint.y;
        CGAffineTransform st = CGAffineTransformMakeTranslation(-sx, -sy);
        st = CGAffineTransformConcat(st, CATransform3DGetAffineTransform(s->_sublayerTransform));
        st = CGAffineTransformConcat(st, CGAffineTransformMakeTranslation(sx, sy));
        t = CGAffineTransformConcat(t, st);
    }
    /* a geometry-flipped superlayer puts its sublayers y down, flipped within its bounds, after
       its sublayer transform */
    if (parent && parent->_f.geometryFlipped) {
        CGRect b = parent->_bounds;
        t = CGAffineTransformConcat(t, CGAffineTransformMake(1, 0, 0, -1, 0, CGRectGetMinY(b) + CGRectGetMaxY(b)));
    }
    return t;
}

static CGAffineTransform
to_super(CALayer *l)
{
    return to_parent(l, l->_superlayer);
}

- (CGRect)frame
{
    return CGRectApplyAffineTransform(_bounds, to_super(self));
}

- (void)setFrame:(CGRect)frame
{
    CGAffineTransform t = CATransform3DGetAffineTransform(_transform);
    CGSize size = frame.size;
    if (!CGAffineTransformIsIdentity(t)) {
        CGAffineTransform inv = CGAffineTransformInvert(t);
        size = CGRectApplyAffineTransform(CGRectMake(0, 0, size.width, size.height), inv).size;
    }
    [self setBounds:CGRectMake(_bounds.origin.x, _bounds.origin.y, size.width, size.height)];
    [self setPosition:CGPointMake(frame.origin.x + frame.size.width * _anchorPoint.x,
                                  frame.origin.y + frame.size.height * _anchorPoint.y)];
}

/*
 * From this layer's coordinates to the space the root layer sits in (the
 * root's own position and transform included, as Core Animation's: a nil
 * layer in the conversions means that space).
 */
static CGAffineTransform
to_root(CALayer *l)
{
    CGAffineTransform t = CGAffineTransformIdentity;
    for (CALayer *x = l; x; x = x->_superlayer)
        t = CGAffineTransformConcat(t, to_super(x));
    return t;
}

static CGAffineTransform
between(CALayer *from, CALayer *to)
{
    CGAffineTransform t = from ? to_root(from) : CGAffineTransformIdentity;
    if (to)
        t = CGAffineTransformConcat(t, CGAffineTransformInvert(to_root(to)));
    return t;
}

- (CGPoint)convertPoint:(CGPoint)p fromLayer:(CALayer *)l { return CGPointApplyAffineTransform(p, between(l, self)); }
- (CGPoint)convertPoint:(CGPoint)p toLayer:(CALayer *)l { return CGPointApplyAffineTransform(p, between(self, l)); }
- (CGRect)convertRect:(CGRect)r fromLayer:(CALayer *)l { return CGRectApplyAffineTransform(r, between(l, self)); }
- (CGRect)convertRect:(CGRect)r toLayer:(CALayer *)l { return CGRectApplyAffineTransform(r, between(self, l)); }
- (CFTimeInterval)convertTime:(CFTimeInterval)t fromLayer:(CALayer *)l { return FinchLayerConvertTime(t, l, self); }
- (CFTimeInterval)convertTime:(CFTimeInterval)t toLayer:(CALayer *)l { return FinchLayerConvertTime(t, self, l); }

- (BOOL)containsPoint:(CGPoint)p
{
    return CGRectContainsPoint(_bounds, p);
}

/* p is in the superlayer's coordinates, as Core Animation's. */
- (CALayer *)hitTest:(CGPoint)p
{
    if (_f.hidden || ![self allowsHitTesting])
        return nil;
    CGPoint local = CGPointApplyAffineTransform(p, CGAffineTransformInvert(to_super(self)));
    if (_f.masksToBounds && ![self containsPoint:local])
        return nil;
    for (CALayer *s in [_sublayers reverseObjectEnumerator]) {
        CALayer *hit = [s hitTest:local];
        if (hit)
            return hit;
    }
    return [self containsPoint:local] ? self : nil;
}

- (CGSize)preferredFrameSize
{
    if ([_layoutManager respondsToSelector:@selector(preferredSizeOfLayer:)])
        return [_layoutManager preferredSizeOfLayer:self];
    return [self frame].size;
}

- (CAAutoresizingMask)autoresizingMask { return _autoresizingMask; }
- (void)setAutoresizingMask:(CAAutoresizingMask)m { _autoresizingMask = m; }

- (void)resizeSublayersWithOldSize:(CGSize)size
{
    for (CALayer *s in [[_sublayers copy] autorelease])
        [s resizeWithOldSuperlayerSize:size];
}

- (void)resizeWithOldSuperlayerSize:(CGSize)old
{
    CAAutoresizingMask m = _autoresizingMask;
    if (!m || !_superlayer)
        return;
    CGSize now = _superlayer->_bounds.size;
    CGRect f = [self frame];
    CGFloat dw = now.width - old.width, dh = now.height - old.height;
    int nx = !!(m & kCALayerMinXMargin) + !!(m & kCALayerWidthSizable) + !!(m & kCALayerMaxXMargin);
    int ny = !!(m & kCALayerMinYMargin) + !!(m & kCALayerHeightSizable) + !!(m & kCALayerMaxYMargin);
    if (nx) {
        if (m & kCALayerMinXMargin)
            f.origin.x += dw / nx;
        if (m & kCALayerWidthSizable)
            f.size.width += dw / nx;
    }
    if (ny) {
        if (m & kCALayerMinYMargin)
            f.origin.y += dh / ny;
        if (m & kCALayerHeightSizable)
            f.size.height += dh / ny;
    }
    [self setFrame:f];
}

#pragma mark The tree

- (CALayer *)superlayer { return _model ? [_model->_superlayer presentationLayer] : _superlayer; }
- (NSArray<CALayer *> *)sublayers
{
    if (_model) {
        NSMutableArray *all = [NSMutableArray array];
        for (CALayer *s in _model->_sublayers)
            [all addObject:[s presentationLayer] ?: s];
        return [all count] ? all : nil;
    }
    return _sublayers ? [[_sublayers copy] autorelease] : nil;
}

- (void)setSublayers:(NSArray<CALayer *> *)sublayers
{
    for (CALayer *s in [self sublayers])
        [s removeFromSuperlayer];
    for (CALayer *s in sublayers)
        [self addSublayer:s];
}

- (void)insertSublayer:(CALayer *)layer atIndex:(unsigned)index
{
    if (!layer)
        return;
    [layer retain];
    [layer removeFromSuperlayer];
    [self _finchWillChange:@"sublayers"];
    if (!_sublayers)
        _sublayers = [[NSMutableArray alloc] init];
    [_sublayers insertObject:layer atIndex:MIN(index, (unsigned)[_sublayers count])];
    layer->_superlayer = self;
    if (_f.committed)
        FinchLayerNeedsCommit(layer);
    [layer release];
    [self setNeedsLayout];
}

- (void)addSublayer:(CALayer *)layer
{
    [self insertSublayer:layer atIndex:(unsigned)[_sublayers count]];
}

- (void)insertSublayer:(CALayer *)layer below:(CALayer *)sibling
{
    NSUInteger i = sibling ? [_sublayers indexOfObjectIdenticalTo:sibling] : NSNotFound;
    [self insertSublayer:layer atIndex:i == NSNotFound ? 0 : (unsigned)i];
}

- (void)insertSublayer:(CALayer *)layer above:(CALayer *)sibling
{
    NSUInteger i = sibling ? [_sublayers indexOfObjectIdenticalTo:sibling] : NSNotFound;
    [self insertSublayer:layer atIndex:i == NSNotFound ? (unsigned)[_sublayers count] : (unsigned)i + 1];
}

- (void)replaceSublayer:(CALayer *)old with:(CALayer *)new
{
    NSUInteger i = [_sublayers indexOfObjectIdenticalTo:old];
    if (i == NSNotFound)
        return;
    [[old retain] autorelease];
    [old removeFromSuperlayer];
    [self insertSublayer:new atIndex:(unsigned)i];
}

- (void)removeFromSuperlayer
{
    CALayer *s = _superlayer;
    if (!s)
        return;
    changed(s);
    [s _finchWillChange:@"sublayers"];
    if (_f.committed)
        FinchLayerNeedsCommit(self);
    _superlayer = nil;
    [s->_sublayers removeObjectIdenticalTo:self];
    [s setNeedsLayout];
}

- (CALayer *)mask { return _mask; }
- (void)setMask:(CALayer *)m
{
    if (m == _mask)
        return;
    [self _finchWillChange:@"mask"];
    if (_mask && _mask->_masked == self) {
        _mask->_masked = nil;
        if (_mask->_f.committed)
            FinchLayerNeedsCommit(_mask);
    }
    [_mask autorelease];
    _mask = [m retain];
    if (m) {
        m->_masked = self;
        if (_f.committed)
            FinchLayerNeedsCommit(m);
    }
    changed(self);
}

/* What shows, as of the last commit: nil for a layer that isn't in a tree that shows. */
- (CALayer *)presentationLayer
{
    if (_model)
        return self;
    return _f.committed ? [self _finchPresentationAt:CACurrentMediaTime()] : nil;
}
- (CALayer *)modelLayer { return _model ?: self; }

- (CALayer *)_finchPresentationAt:(CFTimeInterval)time
{
    FinchLayerLock();
    CALayer *p = [[[self class] alloc] initWithLayer:self];
    p->_model = [self retain];
    p->_superlayer = _superlayer;
    p->_f.committed = NO;
    for (NSString *key in _shown)
        [p setValue:_shown[key] == [NSNull null] ? nil : _shown[key] forKey:key];
    if ([_animationKeys count]) {
        CFTimeInterval local = FinchLayerTime(self, time, YES);
        for (NSString *key in _animationKeys) {
            CAAnimation *a = _animations[key];
            if (![a _finchBegun])
                continue;
            FinchAnimationApply(a, local, p);
            /* (a layer that draws what is animated draws it anew) */
            if ([a isKindOfClass:[CAPropertyAnimation class]] && [[self class] needsDisplayForKey:[(CAPropertyAnimation *)a keyPath]])
                p->_f.needsDisplay = YES;
        }
    }
    if (_f.modified)
        FinchLayerApplyModifiers(self, p);
    FinchLayerUnlock();
    return [p autorelease];
}

- (void)_finchSetModified:(BOOL)flag { _f.modified = flag; }

/* (as in Apple's, it matters to what plays, not to -convertTime:fromLayer:) */
- (BOOL)inheritsTiming { return !_f.ownTiming; }
- (void)setInheritsTiming:(BOOL)flag { _f.ownTiming = !flag; }

- (void)_finchCrossfadeFrom:(id)contents amount:(CGFloat)amount
{
    [_fadeFrom autorelease];
    _fadeFrom = [contents retain];
    _fade = MAX(0, MIN(1, amount));
}

/* This layer and those in it as they show, for good: a tree of its own that nothing changes. */
- (CALayer *)_finchFrozenAt:(CFTimeInterval)time
{
    CALayer *p = [self _finchPresentationAt:time];
    [p->_model autorelease];
    p->_model = nil;
    p->_superlayer = nil;
    p->_delegate = nil;
    p->_f.needsDisplay = p->_f.needsLayout = p->_f.modified = NO;
    /* (a transition that goes on starts the next one from where it ends) */
    [p->_transition release], p->_transition = nil;
    NSMutableArray *inside = [[NSMutableArray alloc] init];
    for (CALayer *s in _shownSublayers ?: _sublayers) {
        CALayer *f = [s _finchFrozenAt:time];
        f->_superlayer = p;
        [inside addObject:f];
    }
    [p->_sublayers release];
    p->_sublayers = inside;
    CALayer *mask = _f.maskChanged ? _shownMask : _mask;
    if (mask) {
        p->_mask = [[mask _finchFrozenAt:time] retain];
        p->_mask->_masked = p;
    }
    return p;
}

static const char transition_from_key, transition_picture_key;


- (void)_finchFreezeForTransition:(CATransition *)transition
{
    objc_setAssociatedObject(transition, &transition_from_key, [self _finchFrozenAt:CACurrentMediaTime()], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

/* What another process's layer changes from: it is in the transition as its description says, and doesn't play here. */
- (void)_finchTransition:(CATransition *)transition from:(CALayer *)before amount:(CGFloat)amount
{
    objc_setAssociatedObject(transition, &transition_from_key, before, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [self _finchTransition:transition amount:amount];
}

/* The transition this presentation is in, what it is from and how far. */
- (CATransition *)_finchTransitionFrom:(CALayer **)before amount:(CGFloat *)amount
{
    *before = _transition ? objc_getAssociatedObject(_transition, &transition_from_key) : nil;
    *amount = _transitionAmount;
    return _transition;
}

- (void)_finchTransition:(CATransition *)transition amount:(CGFloat)amount
{
    [_transition autorelease];
    _transition = [transition retain];
    _transitionAmount = amount;
}

- (CALayer *)_finchParent { return _superlayer ?: _masked; }
- (BOOL)_finchCommitted { return _f.committed; }
- (void)_finchChanged { changed(self); }
- (FinchTiming)_finchTiming:(BOOL)committed { return committed ? _committedTiming : _timing; }
- (NSArray<NSString *> *)_finchAnimationKeys { return _animationKeys; }

- (void)_finchSetCommitted:(BOOL)flag
{
    _f.committed = flag;
    [self _finchCommitValues];
    [_mask _finchSetCommitted:flag];
    for (CALayer *s in _sublayers)
        [s _finchSetCommitted:flag];
    /* (what was kept after it ended goes with the tree too) */
    if (!flag)
        for (NSString *key in [[_animationKeys copy] autorelease])
            if ([_animations[key] _finchBegun] && [_animations[key] isRemovedOnCompletion] == NO)
                [self removeAnimationForKey:key];
}

- (void)_finchCommitValues
{
    [_shown removeAllObjects];
    [_shownSublayers release], _shownSublayers = nil;
    [_shownMask release], _shownMask = nil;
    _f.maskChanged = NO;
    _committedTiming = _timing;
    /* As on macOS, a surface is in use while a layer shows it: who draws into several by turns
       (Chromium does) asks which of them may be drawn into. */
    IOSurfaceRef now = _f.committed && _contents ? FinchContentsSurface(_contents) : NULL;
    if (now == _inUse)
        return;
    if (now) {
        CFRetain(now);
        IOSurfaceIncrementUseCount(now);
    }
    if (_inUse) {
        IOSurfaceDecrementUseCount(_inUse);
        CFRelease(_inUse);
    }
    _inUse = now;
}

/* A property is about to change: until the next commit the old value shows, and the key's
   action runs. Only for layers that show, as Core Animation's. */
- (void)_finchWillChange:(NSString *)key
{
    if (!_f.committed || _model)
        return;
    if (!_shown)
        _shown = [[NSMutableDictionary alloc] init];
    if (!_shown[key] && ![key isEqualToString:@"sublayers"] && ![key isEqualToString:@"mask"])
        _shown[key] = [self valueForKey:key] ?: [NSNull null];
    if (!_shownSublayers && [key isEqualToString:@"sublayers"])
        _shownSublayers = _sublayers ? [_sublayers copy] : [[NSArray alloc] init];
    if (!_f.maskChanged && [key isEqualToString:@"mask"]) {
        _f.maskChanged = YES;
        _shownMask = [_mask retain];
    }
    FinchLayerWillChange(self, key);
}

#pragma mark Layout

- (id<CALayoutManager>)layoutManager { return _layoutManager; }
- (void)setLayoutManager:(id<CALayoutManager>)m { _layoutManager = m; }
- (BOOL)needsLayout { return _f.needsLayout; }
- (void)setNeedsLayout { _f.needsLayout = YES; changed(self); }

- (void)layoutSublayers
{
    if ([_layoutManager respondsToSelector:@selector(layoutSublayersOfLayer:)])
        [_layoutManager layoutSublayersOfLayer:self];
    if ([(id)_delegate respondsToSelector:@selector(layoutSublayersOfLayer:)])
        [_delegate layoutSublayersOfLayer:self];
}

- (void)layoutIfNeeded
{
    if (_f.needsLayout) {
        _f.needsLayout = NO;
        [self layoutSublayers];
    }
    for (CALayer *s in [[_sublayers copy] autorelease])
        [s layoutIfNeeded];
}

#pragma mark Properties

#define FLAG(get, set, field)                 \
    -(BOOL)get { return _f.field; }          \
    -(void)set:(BOOL)v { _f.field = v; changed(self); }
#define SHOWN_FLAG(get, set, field)           \
    -(BOOL)get { return _f.field; }          \
    -(void)set:(BOOL)v                       \
    {                                        \
        if (v != _f.field)                   \
            [self _finchWillChange:@#field]; \
        _f.field = v;                        \
        changed(self);                       \
    }

SHOWN_FLAG(isHidden, setHidden, hidden)
SHOWN_FLAG(masksToBounds, setMasksToBounds, masksToBounds)
FLAG(isDoubleSided, setDoubleSided, doubleSided)
/* A flipped view's layer says its geometry is flipped, as on macOS. AppKit draws the tree in the view's own space, where
   y is down already, so that only tells which way up pictures go. */
- (BOOL)isGeometryFlipped { return _f.geometryFlipped != _f.viewFlipped; }
- (void)setGeometryFlipped:(BOOL)v
{
    v = (v != NO) != _f.viewFlipped;
    if (v != _f.geometryFlipped)
        [self _finchWillChange:@"geometryFlipped"];
    _f.geometryFlipped = v;
    changed(self);
}
- (void)_finchSetViewFlipped:(BOOL)flag
{
    if (_f.viewFlipped == (flag != NO))
        return;
    _f.viewFlipped = flag != NO;
    changed(self);
}
FLAG(isOpaque, setOpaque, opaque)
FLAG(needsDisplayOnBoundsChange, setNeedsDisplayOnBoundsChange, needsDisplayOnBoundsChange)
FLAG(drawsAsynchronously, setDrawsAsynchronously, drawsAsynchronously)
FLAG(shouldRasterize, setShouldRasterize, shouldRasterize)
FLAG(allowsEdgeAntialiasing, setAllowsEdgeAntialiasing, allowsEdgeAntialiasing)
FLAG(allowsGroupOpacity, setAllowsGroupOpacity, allowsGroupOpacity)
#undef FLAG
#undef SHOWN_FLAG

/* (what another process's tree is in, where its host keeps the flip) */
_Thread_local BOOL FinchHostFlipped;

- (BOOL)contentsAreFlipped
{
    BOOL flipped = FinchHostFlipped;
    for (CALayer *l = self; l; l = l->_superlayer)
        if (l->_f.geometryFlipped != l->_f.viewFlipped)
            flipped = !flipped;
    return flipped;
}

- (float)opacity { return _opacity; }
- (void)setOpacity:(float)o {
    if (o == _opacity)
        return;
    [self _finchWillChange:@"opacity"];
    _opacity = o;
    changed(self);
}
- (id)contents { return _contents; }
- (void)setContents:(id)c
{
    if (c != _contents)
        [self _finchWillChange:@"contents"];
    [c retain];
    [_contents release];
    _contents = c;
    changed(self);
}
- (CGRect)contentsRect { return _contentsRect; }
- (void)setContentsRect:(CGRect)r {
    if (CGRectEqualToRect(r, _contentsRect))
        return;
    [self _finchWillChange:@"contentsRect"];
    _contentsRect = r;
    changed(self);
}
- (CGRect)contentsCenter { return _contentsCenter; }
- (void)setContentsCenter:(CGRect)r {
    if (CGRectEqualToRect(r, _contentsCenter))
        return;
    [self _finchWillChange:@"contentsCenter"];
    _contentsCenter = r;
    changed(self);
}
- (CALayerContentsGravity)contentsGravity { return _contentsGravity; }
- (void)setContentsGravity:(CALayerContentsGravity)g { [_contentsGravity autorelease]; _contentsGravity = [g copy]; }
- (CALayerContentsFilter)minificationFilter { return _minFilter; }
- (void)setMinificationFilter:(CALayerContentsFilter)f { [_minFilter autorelease]; _minFilter = [f copy]; }
- (CALayerContentsFilter)magnificationFilter { return _magFilter; }
- (void)setMagnificationFilter:(CALayerContentsFilter)f { [_magFilter autorelease]; _magFilter = [f copy]; }
- (float)minificationFilterBias { return 0; }
- (void)setMinificationFilterBias:(float)b {}
- (CGFloat)contentsScale { return _contentsScale; }
- (void)setContentsScale:(CGFloat)s {
    if (s == _contentsScale)
        return;
    [self _finchWillChange:@"contentsScale"];
    _contentsScale = s;
    changed(self);
}
- (CGFloat)rasterizationScale { return _rasterizationScale; }
- (void)setRasterizationScale:(CGFloat)s { _rasterizationScale = s; }
- (CALayerContentsFormat)contentsFormat { return kCAContentsFormatRGBA8Uint; }
- (void)setContentsFormat:(CALayerContentsFormat)f {}

- (CGColorRef)backgroundColor { return _backgroundColor; }
- (void)setBackgroundColor:(CGColorRef)c {
    if (CGColorEqualToColor(c, _backgroundColor))
        return;
    [self _finchWillChange:@"backgroundColor"];
    set_color(&_backgroundColor, c);
    changed(self);
}
- (CGColorRef)borderColor { return _borderColor; }
- (void)setBorderColor:(CGColorRef)c {
    if (CGColorEqualToColor(c, _borderColor))
        return;
    [self _finchWillChange:@"borderColor"];
    set_color(&_borderColor, c);
    changed(self);
}
- (CGColorRef)shadowColor { return _shadowColor; }
- (void)setShadowColor:(CGColorRef)c {
    if (CGColorEqualToColor(c, _shadowColor))
        return;
    [self _finchWillChange:@"shadowColor"];
    set_color(&_shadowColor, c);
    changed(self);
}
- (CGFloat)borderWidth { return _borderWidth; }
- (void)setBorderWidth:(CGFloat)w {
    if (w == _borderWidth)
        return;
    [self _finchWillChange:@"borderWidth"];
    _borderWidth = w;
    changed(self);
}
- (CGFloat)cornerRadius { return _cornerRadius; }
- (void)setCornerRadius:(CGFloat)r {
    if (r == _cornerRadius)
        return;
    [self _finchWillChange:@"cornerRadius"];
    _cornerRadius = r;
    changed(self);
}
- (CACornerMask)maskedCorners { return _maskedCorners; }
- (void)setMaskedCorners:(CACornerMask)m {
    if (m == _maskedCorners)
        return;
    [self _finchWillChange:@"maskedCorners"];
    _maskedCorners = m;
    changed(self);
}
- (CALayerCornerCurve)cornerCurve { return kCACornerCurveCircular; }
- (void)setCornerCurve:(CALayerCornerCurve)c {}
- (float)shadowOpacity { return _shadowOpacity; }
- (void)setShadowOpacity:(float)o {
    if (o == _shadowOpacity)
        return;
    [self _finchWillChange:@"shadowOpacity"];
    _shadowOpacity = o;
    changed(self);
}
- (CGSize)shadowOffset { return _shadowOffset; }
- (void)setShadowOffset:(CGSize)o {
    if (CGSizeEqualToSize(o, _shadowOffset))
        return;
    [self _finchWillChange:@"shadowOffset"];
    _shadowOffset = o;
    changed(self);
}
- (CGFloat)shadowRadius { return _shadowRadius; }
- (void)setShadowRadius:(CGFloat)r {
    if (r == _shadowRadius)
        return;
    [self _finchWillChange:@"shadowRadius"];
    _shadowRadius = r;
    changed(self);
}
- (CGPathRef)shadowPath { return _shadowPath; }
- (void)setShadowPath:(CGPathRef)p {
    if (p == _shadowPath)
        return;
    [self _finchWillChange:@"shadowPath"];
    CGPathRetain(p);
    CGPathRelease(_shadowPath);
    _shadowPath = p;
    changed(self);
}
- (CAEdgeAntialiasingMask)edgeAntialiasingMask { return _edgeMask; }
- (void)setEdgeAntialiasingMask:(CAEdgeAntialiasingMask)m { _edgeMask = m; }
- (id<CALayerDelegate>)delegate { return _delegate; }
- (void)setDelegate:(id<CALayerDelegate>)d { _delegate = d; }
- (NSString *)name { return _name; }
- (void)setName:(NSString *)n { [_name autorelease]; _name = [n copy]; }
- (NSDictionary *)actions { return _actions; }
- (void)setActions:(NSDictionary *)a { [_actions autorelease]; _actions = [a copy]; }
- (NSDictionary *)style { return _style; }
- (void)setStyle:(NSDictionary *)s { [_style autorelease]; _style = [s copy]; }
- (NSArray *)filters { return _values[@"_finchFilters"]; }
- (void)setFilters:(NSArray *)f { [self _finchSetFilter:[[f copy] autorelease] forKey:@"_finchFilters"]; }
- (NSArray *)backgroundFilters { return nil; }
- (void)setBackgroundFilters:(NSArray *)f {}
- (id)compositingFilter { return _values[@"_finchCompositingFilter"]; }
- (void)setCompositingFilter:(id)f { [self _finchSetFilter:f forKey:@"_finchCompositingFilter"]; }
- (void)_finchSetFilter:(id)f forKey:(NSString *)key
{
    if (f == _values[key])
        return;
    if (!_values)
        _values = [[NSMutableDictionary alloc] init];
    if (f)
        _values[key] = f;
    else
        [_values removeObjectForKey:key];
    changed(self);
}
- (NSArray *)constraints { return [_constraints count] ? [[_constraints copy] autorelease] : nil; }
- (void)setConstraints:(NSArray *)c { [_constraints release]; _constraints = [c mutableCopy]; }
- (void)addConstraint:(id)c
{
    if (!_constraints)
        _constraints = [[NSMutableArray alloc] init];
    [_constraints addObject:c];
}
- (BOOL)wantsExtendedDynamicRangeContent { return NO; }
- (void)setWantsExtendedDynamicRangeContent:(BOOL)f {}
/* (kept as values: Finch composites in standard range, so nothing is tone mapped) */
- (NSString *)preferredDynamicRange { return [self valueForUndefinedKey:@"preferredDynamicRange"]; }
- (void)setPreferredDynamicRange:(NSString *)r { [self setValue:[[r copy] autorelease] forUndefinedKey:@"preferredDynamicRange"]; }
- (NSString *)toneMapMode { return [self valueForUndefinedKey:@"toneMapMode"]; }
- (void)setToneMapMode:(NSString *)m { [self setValue:[[m copy] autorelease] forUndefinedKey:@"toneMapMode"]; }
- (BOOL)toneMapToStandardDynamicRange { return [[self valueForUndefinedKey:@"toneMapToStandardDynamicRange"] boolValue]; }
- (void)setToneMapToStandardDynamicRange:(BOOL)f { [self setValue:@(f) forUndefinedKey:@"toneMapToStandardDynamicRange"]; }

#pragma mark Drawing

- (BOOL)needsDisplay { return _f.needsDisplay; }
- (void)setNeedsDisplay { _f.needsDisplay = YES; changed(self); }
- (void)setNeedsDisplayInRect:(CGRect)r { _f.needsDisplay = YES; changed(self); }

- (void)displayIfNeeded
{
    if (_f.needsDisplay)
        [self display];
}

/* As Core Animation's: the delegate's -displayLayer:, else draw into a fresh bitmap that becomes the contents. */
- (void)display
{
    _f.needsDisplay = NO;
    if (getenv("FINCH_TRACE_DISPLAY"))
        fprintf(stderr, "display: layer %s %p %s\n", class_getName([self class]), self,
                NSStringFromRect(NSRectFromCGRect(_bounds)).UTF8String);
    if ([(id)_delegate respondsToSelector:@selector(displayLayer:)]) {
        [_delegate displayLayer:self];
        return;
    }
    /* as Core Animation's: contents are drawn only by a layer that draws (its class overrides
       -drawInContext:, or its delegate draws it); otherwise they are whatever was set */
    BOOL draws = method_getImplementation(class_getInstanceMethod([self class], @selector(drawInContext:))) !=
                     method_getImplementation(class_getInstanceMethod([CALayer class], @selector(drawInContext:))) ||
                 [(id)_delegate respondsToSelector:@selector(drawLayer:inContext:)];
    if (!draws)
        return;
    if ([(id)_delegate respondsToSelector:@selector(layerWillDraw:)])
        [_delegate layerWillDraw:self];
    size_t w = (size_t)ceil(_bounds.size.width * _contentsScale), h = (size_t)ceil(_bounds.size.height * _contentsScale);
    if (!w || !h)
        return;
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef cg = CGBitmapContextCreate(NULL, w, h, 8, 0, cs,
                                            kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    CGColorSpaceRelease(cs);
    if (!cg)
        return;
    CGContextScaleCTM(cg, _contentsScale, _contentsScale);
    /* as Core Animation's: flipped contents are drawn with y down */
    if ([self contentsAreFlipped]) {
        CGContextTranslateCTM(cg, 0, _bounds.size.height);
        CGContextScaleCTM(cg, 1, -1);
    }
    CGContextTranslateCTM(cg, -_bounds.origin.x, -_bounds.origin.y);
    [self drawInContext:cg];
    CGImageRef image = CGBitmapContextCreateImage(cg);
    CGContextRelease(cg);
    [self setContents:(id)image];
    CGImageRelease(image);
}

- (void)drawInContext:(CGContextRef)ctx
{
    if ([(id)_delegate respondsToSelector:@selector(drawLayer:inContext:)])
        [_delegate drawLayer:self inContext:ctx];
}

/* Where the contents go in the bounds, by the gravity. */
static CGRect
contents_rect(CALayer *l, CGSize image)
{
    CGRect b = l->_bounds;
    NSString *g = l->_contentsGravity;
    CGSize s = CGSizeMake(image.width / l->_contentsScale, image.height / l->_contentsScale);
    if ([g isEqualToString:kCAGravityResize] || !s.width || !s.height)
        return b;
    if ([g isEqualToString:kCAGravityResizeAspect] || [g isEqualToString:kCAGravityResizeAspectFill]) {
        CGFloat k = [g isEqualToString:kCAGravityResizeAspect] ? MIN(b.size.width / s.width, b.size.height / s.height)
                                                               : MAX(b.size.width / s.width, b.size.height / s.height);
        s = CGSizeMake(s.width * k, s.height * k);
        return CGRectMake(CGRectGetMidX(b) - s.width / 2, CGRectGetMidY(b) - s.height / 2, s.width, s.height);
    }
    CGFloat x = CGRectGetMidX(b) - s.width / 2, y = CGRectGetMidY(b) - s.height / 2;
    if ([g hasSuffix:@"eft"])  /* left, topLeft, bottomLeft */
        x = CGRectGetMinX(b);
    if ([g hasSuffix:@"ight"])
        x = CGRectGetMaxX(b) - s.width;
    if ([g hasPrefix:@"top"])
        y = CGRectGetMaxY(b) - s.height;
    if ([g hasPrefix:@"bottom"])
        y = CGRectGetMinY(b);
    return CGRectMake(x, y, s.width, s.height);
}

static CGPathRef
rounded(CGRect r, CGFloat radius)
{
    radius = MIN(radius, MIN(r.size.width, r.size.height) / 2);
    return CGPathCreateWithRoundedRect(r, radius, radius, NULL);
}

/* While a screen's view of a tree is drawn, the time it is drawn for; otherwise (an app's own
   -renderInContext:) 0, and the model's values draw. */
static _Thread_local CFTimeInterval drawn_for;

static CALayer *
as_drawn(CALayer *l)
{
    if (!drawn_for || !l->_f.committed || (![l->_animationKeys count] && ![l->_shown count] && !l->_f.modified))
        return l;
    if (l->_f.needsDisplay)
        [l display];
    return [l _finchPresentationAt:drawn_for];
}

/* One of a replicator's copies of its sublayers. */
typedef struct {
    CATransform3D transform; /* in the replicator's coordinates */
    float color[4];
    BOOL tinted;
    CFTimeInterval time; /* what it shows is as of then */
} Copy;

/* Its nth, or NO if there is none. */
static BOOL
find_copy(CALayer *l, NSInteger n, Copy *copy)
{
    CAReplicatorLayer *r = (CAReplicatorLayer *)l;
    if (n >= (drawn_for ? MAX(1, [r instanceCount]) : [r instanceCount])) /* (none shows the sublayers, as one does) */
        return NO;
    /* (about the anchor point; each a step further than the one before) */
    CGFloat ax = l->_bounds.origin.x + l->_bounds.size.width * l->_anchorPoint.x, ay = l->_bounds.origin.y + l->_bounds.size.height * l->_anchorPoint.y;
    CATransform3D step = [r instanceTransform], t = CATransform3DMakeTranslation(-ax, -ay, -l->_anchorPointZ);
    for (NSInteger k = 0; k < n; k++)
        t = CATransform3DConcat(t, step);
    copy->transform = CATransform3DConcat(t, CATransform3DMakeTranslation(ax, ay, l->_anchorPointZ));
    const CGFloat *c = [r instanceColor] && CGColorGetNumberOfComponents([r instanceColor]) == 4 ? CGColorGetComponents([r instanceColor]) : NULL;
    const float more[] = {[r instanceRedOffset], [r instanceGreenOffset], [r instanceBlueOffset], [r instanceAlphaOffset]};
    copy->tinted = NO;
    for (int k = 0; k < 4; k++) {
        copy->color[k] = MAX(0, MIN(1, (c ? (float)c[k] : 1) + more[k] * (float)n));
        copy->tinted |= copy->color[k] < 1;
    }
    copy->time = drawn_for - [r instanceDelay] * (double)n;
    return YES;
}

/* From this layer's coordinates to its superlayer's, in space, with the layer moved there; no superlayer: its own. */
static CATransform3D
to_parent_moved(CALayer *l, CALayer *parent, CGSize by, const Copy *copy)
{
    if (!parent)
        return CATransform3DMakeTranslation(by.width, by.height, 0);
    CGFloat ax = l->_bounds.origin.x + l->_bounds.size.width * l->_anchorPoint.x, ay = l->_bounds.origin.y + l->_bounds.size.height * l->_anchorPoint.y;
    CATransform3D t = CATransform3DConcat(CATransform3DMakeTranslation(-ax, -ay, -l->_anchorPointZ), l->_transform);
    t = CATransform3DConcat(t, CATransform3DMakeTranslation(l->_position.x + by.width, l->_position.y + by.height, l->_zPosition));
    if (!CATransform3DIsIdentity(parent->_sublayerTransform)) {
        CGFloat sx = parent->_bounds.origin.x + parent->_bounds.size.width * parent->_anchorPoint.x;
        CGFloat sy = parent->_bounds.origin.y + parent->_bounds.size.height * parent->_anchorPoint.y;
        t = CATransform3DConcat(t, CATransform3DMakeTranslation(-sx, -sy, -parent->_anchorPointZ));
        t = CATransform3DConcat(t, parent->_sublayerTransform);
        t = CATransform3DConcat(t, CATransform3DMakeTranslation(sx, sy, parent->_anchorPointZ));
    }
    if (copy) /* (it has none of the sublayer transform's perspective) */
        t = CATransform3DConcat(t, copy->transform);
    if (parent->_f.geometryFlipped) {
        CGRect b = parent->_bounds;
        t = CATransform3DConcat(t, CATransform3DMakeAffineTransform(CGAffineTransformMake(1, 0, 0, -1, 0, CGRectGetMinY(b) + CGRectGetMaxY(b))));
    }
    return t;
}

static const char copies_key;

/* What is in a layer; in the nth copy, if a replicator's differ (another process's, as each was at its time). */
static NSArray<CALayer *> *
sublayers_in(CALayer *l, NSInteger n)
{
    NSArray<NSArray<CALayer *> *> *copies = n > 0 ? objc_getAssociatedObject(l->_model ?: l, &copies_key) : nil;
    return n > 0 && n <= (NSInteger)copies.count ? copies[(NSUInteger)n - 1] : (l->_model ?: l)->_sublayers;
}

/* A box around all a layer draws, in its own coordinates. */
static CGRect
extent_of(CALayer *l)
{
    CGRect r = l->_bounds;
    if (l->_f.masksToBounds && !(l->_shadowOpacity > 0))
        return r;
    if ([l _finchDrawsOutside])
        r = CGRectUnion(r, [l _finchExtent]);
    Copy copy;
    BOOL copies = [l isKindOfClass:[CAReplicatorLayer class]];
    CFTimeInterval now = drawn_for;
    for (NSInteger k = 0; !l->_f.masksToBounds && (copies ? find_copy(l, k, &copy) : k < 1); k++) {
        if (copies && now)
            drawn_for = copy.time;
        for (CALayer *s in sublayers_in(l, copies ? k : 0)) {
            CALayer *d = as_drawn(s);
            if (!d->_f.hidden) {
                CGRect box = extent_of(d);
                if (d->_transition) /* (what comes in and goes out does so past its bounds) */
                    box = CGRectUnion(box, CGRectInset(d->_bounds, -d->_bounds.size.width, -d->_bounds.size.height));
                r = CGRectUnion(r, FinchTransformRect(to_parent_moved(d, l, CGSizeZero, copies ? &copy : NULL), box));
            }
        }
        drawn_for = now;
    }
    if (l->_shadowOpacity > 0)
        r = CGRectUnion(r, CGRectOffset(CGRectInset(r, -3 * l->_shadowRadius, -3 * l->_shadowRadius), l->_shadowOffset.width, l->_shadowOffset.height));
    return r;
}

/*
 * Siblings share a space: what is nearer covers what is farther, and layers that cross are cut where they meet. Each
 * is a flat piece; one's plane parts the others into those behind it, drawn before, and those in front, drawn after,
 * and cuts the ones it goes through. Layers in the same plane keep their order.
 */
typedef struct {
    CALayer *layer, *parent;
    CATransform3D outer, place; /* where the parent's coordinates are, and its own */
    BOOL copied;
    Copy copy; /* the one of its superlayer's that it is in */
    double plane[4];  /* 0 for the points of its plane, and more on the side the viewer is */
    int corners;      /* what is left of it once cut, in its own coordinates; 0: all */
    CGPoint corner[16];
} Piece;

static void draw_placed(const Piece *piece, CGContextRef cg);

static void
find_plane(Piece *p)
{
    CATransform3D m = p->place;
    double u[4] = {m.m11, m.m12, m.m13, m.m14}, v[4] = {m.m21, m.m22, m.m23, m.m24}, o[4] = {m.m41, m.m42, m.m43, m.m44}, length = 0;
    for (int k = 0; k < 4; k++) {
        int a = (k + 1) % 4, b = (k + 2) % 4, c = (k + 3) % 4;
        p->plane[k] = (k % 2 ? -1 : 1) * (u[a] * (v[b] * o[c] - v[c] * o[b]) - u[b] * (v[a] * o[c] - v[c] * o[a]) + u[c] * (v[a] * o[b] - v[b] * o[a]));
        if (k < 3)
            length += p->plane[k] * p->plane[k];
    }
    length = sqrt(length) * (p->plane[2] < 0 ? -1 : 1);
    if (length != 0)
        for (int k = 0; k < 4; k++)
            p->plane[k] /= length;
}

static double
side_of(const Piece *p, CGPoint c, const double plane[4])
{
    CATransform3D m = p->place;
    return (c.x * m.m11 + c.y * m.m21 + m.m41) * plane[0] + (c.x * m.m12 + c.y * m.m22 + m.m42) * plane[1] +
           (c.x * m.m13 + c.y * m.m23 + m.m43) * plane[2] + (c.x * m.m14 + c.y * m.m24 + m.m44) * plane[3];
}

/* What of a piece is on one side of a plane. */
static Piece
cut(const Piece *p, const double plane[4], double sign)
{
    Piece out = *p;
    out.corners = 0;
    for (int k = 0; k < p->corners; k++) {
        CGPoint a = p->corner[k], b = p->corner[(k + 1) % p->corners];
        double x = sign * side_of(p, a, plane), y = sign * side_of(p, b, plane);
        if (x >= 0 && out.corners < 16)
            out.corner[out.corners++] = a;
        if ((x > 0 && y < 0) || (x < 0 && y > 0)) {
            double t = x / (x - y);
            if (out.corners < 16)
                out.corner[out.corners++] = CGPointMake(a.x + t * (b.x - a.x), a.y + t * (b.y - a.y));
        }
    }
    return out;
}

static void
draw_apart(const Piece *pieces, NSUInteger count, CGContextRef cg)
{
    if (!count)
        return;
    const Piece *first = pieces;
    Piece *behind = malloc(3 * count * sizeof *behind), *before = behind + count, *with = before + count;
    NSUInteger far = 0, near = 0, same = 0;
    for (NSUInteger i = 0; i < count; i++) {
        const Piece *p = pieces + i;
        double least = 0, most = 0;
        for (int k = 0; k < p->corners; k++) {
            double d = side_of(p, p->corner[k], first->plane);
            least = MIN(least, d), most = MAX(most, d);
        }
        const double close = 1e-3;
        if (p == first || (least > -close && most < close)) {
            with[same++] = *p;
        } else if (least > -close) {
            before[near++] = *p;
        } else if (most < close) {
            behind[far++] = *p;
        } else {
            before[near++] = cut(p, first->plane, 1);
            behind[far++] = cut(p, first->plane, -1);
        }
    }
    draw_apart(behind, far, cg);
    for (NSUInteger i = 0; i < same; i++)
        draw_placed(with + i, cg);
    draw_apart(before, near, cg);
    free(behind);
}

typedef struct { Piece *all; NSUInteger count, room; } Pieces;

/* Whether what is in a layer is in the space around it. */
static BOOL
shares_space(CALayer *l)
{
    return [l isKindOfClass:[CATransformLayer class]] || ([l isKindOfClass:[CAReplicatorLayer class]] && [(CAReplicatorLayer *)l preservesDepth]);
}

/* A layer's sublayers as pieces. A transform layer has no plane of its own: what is in it shares the space. */
static void
gather(CALayer *parent, CATransform3D outer, const Copy *copy, NSInteger nth, Pieces *to)
{
    if (!copy && [parent isKindOfClass:[CAReplicatorLayer class]]) {
        CFTimeInterval now = drawn_for;
        Copy each;
        for (NSInteger n = 0; find_copy(parent, n, &each); n++) {
            drawn_for = each.time;
            if (each.color[3] > 0)
                gather(parent, outer, &each, n, to);
            drawn_for = now;
        }
        return;
    }
    for (CALayer *sub in sublayers_in(parent, nth)) {
        CALayer *l = as_drawn(sub);
        if (l->_f.hidden || l->_opacity <= 0)
            continue;
        CATransform3D place = CATransform3DConcat(to_parent_moved(l, parent, CGSizeZero, copy), outer);
        if (shares_space(l) && l->_opacity >= 1 && !l->_transition && !(copy && copy->tinted)) {
            gather(l, place, NULL, 0, to);
            continue;
        }
        if (to->count == to->room)
            to->all = reallocf(to->all, (to->room = MAX(8, 2 * to->room)) * sizeof(Piece));
        to->all[to->count++] = (Piece){.layer = l, .parent = parent, .outer = outer, .place = place, .copied = copy != NULL, .copy = copy ? *copy : (Copy){.time = drawn_for}};
    }
}

/* (the layers stay as long as the pool that as_drawn's are in) */
static void
draw_together(CALayer *parent, CATransform3D outer, CGContextRef cg)
{
    Pieces found = {0};
    gather(parent, outer, NULL, 0, &found);
    Piece *pieces = found.all;
    NSUInteger used = found.count;
    BOOL level = YES, sorted = YES; /* (all face the viewer) */
    double last = -INFINITY;
    for (NSUInteger i = 0; i < used; i++) {
        CATransform3D m = pieces[i].place;
        level &= fabs(m.m13) < 1e-9 && fabs(m.m23) < 1e-9 && fabs(m.m14) < 1e-9 && fabs(m.m24) < 1e-9;
        double z = m.m43 / m.m44;
        sorted &= z >= last;
        last = z;
    }
    if (level) {
        /* (one after another by depth, and in their order at the same) */
        if (!sorted)
            mergesort_b(pieces, used, sizeof *pieces, ^int(const void *a, const void *b) {
                const CATransform3D *m = &((const Piece *)a)->place, *n = &((const Piece *)b)->place;
                double x = m->m43 / m->m44, y = n->m43 / n->m44;
                return x < y ? -1 : x > y;
            });
        for (NSUInteger i = 0; i < used; i++)
            draw_placed(pieces + i, cg);
    } else {
        for (NSUInteger i = 0; i < used; i++) {
            CGRect r = extent_of(pieces[i].layer);
            CGPoint c[] = {{CGRectGetMinX(r), CGRectGetMinY(r)}, {CGRectGetMaxX(r), CGRectGetMinY(r)}, {CGRectGetMaxX(r), CGRectGetMaxY(r)}, {CGRectGetMinX(r), CGRectGetMaxY(r)}};
            memcpy(pieces[i].corner, c, sizeof c);
            pieces[i].corners = 4;
            find_plane(pieces + i);
        }
        draw_apart(pieces, used, cg);
    }
    free(pieces);
}

/* A layer in its place, moved and faded, or what a cut left of it. */
static void
draw_part(CALayer *s, const Piece *piece, CGContextRef cg, CGSize by, CGFloat alpha, CGBlendMode mode)
{
    CALayer *parent = piece->parent;
    CATransform3D outer = piece->outer;
    if (!s || alpha <= 0)
        return;
    CATransform3D place = CATransform3DConcat(to_parent_moved(s, parent, by, piece->copied ? &piece->copy : NULL), outer);
    if (!s->_f.doubleSided && FinchTransformShowsBack(place))
        return;
    BOOL whole = s != piece->layer || s->_transition || !piece->corners;
    if (!whole && piece->corners == 4) {
        CGRect r = extent_of(s);
        whole = CGPointEqualToPoint(piece->corner[0], r.origin) && piece->corner[2].x == CGRectGetMaxX(r) && piece->corner[2].y == CGRectGetMaxY(r);
    }
    void (^draw)(CGContextRef) = ^(CGContextRef c) {
        if (!whole) {
            CGContextAddLines(c, piece->corner, (size_t)piece->corners);
            CGContextClosePath(c);
            CGContextClip(c);
        }
        [s _finchRenderInContext:c];
    };
    CGContextSaveGState(cg);
    BOOL group = alpha < 1 || mode != kCGBlendModeNormal;
    if (group) {
        CGContextSetAlpha(cg, alpha);
        CGContextSetBlendMode(cg, mode);
        CGContextBeginTransparencyLayer(cg, NULL);
    }
    if (shares_space(s)) {
        /* (one that fades, or whose tree this is) */
        if (!s->_f.hidden && s->_opacity > 0)
            draw_together(s, place, cg);
    } else if (FinchTransformIsFlat(place)) {
        CGContextConcatCTM(cg, FinchTransformFlattened(place));
        draw(cg);
    } else {
        FinchDrawInPerspective(cg, place, extent_of(s), draw);
    }
    if (group)
        CGContextEndTransparencyLayer(cg);
    CGContextRestoreGState(cg);
}

/*
 * What a transition shows on its way: what was and what is, each moved and faded. As Core Animation's: a fade mixes the
 * two; the others move one or both by the layer's size, along its superlayer's axes and past its bounds, and fade the
 * new one in during the first half and the old one out during the second.
 */
typedef void (^Shown)(CGSize by, CGFloat alpha, CGBlendMode mode);
static void
draw_transition(CATransition *t, CGFloat p, CGSize size, CGContextRef cg, Shown was, Shown is)
{
    NSString *type = [t type], *from = [t subtype];
    BOOL moves = [type isEqualToString:kCATransitionMoveIn], pushes = [type isEqualToString:kCATransitionPush], reveals = [type isEqualToString:kCATransitionReveal];
    if (!moves && !pushes && !reveals) {
        CGContextBeginTransparencyLayer(cg, NULL);
        was(CGSizeZero, 1 - p, kCGBlendModeNormal);
        is(CGSizeZero, p, kCGBlendModePlusLighter);
        CGContextEndTransparencyLayer(cg);
        return;
    }
    /* (the way things go; from the left when nothing is said) */
    CGSize way = CGSizeMake(size.width, 0);
    if ([from isEqualToString:kCATransitionFromRight])
        way.width = -way.width;
    else if ([from isEqualToString:kCATransitionFromTop])
        way = CGSizeMake(0, -size.height);
    else if ([from isEqualToString:kCATransitionFromBottom])
        way = CGSizeMake(0, size.height);
    CGSize in = reveals ? CGSizeZero : CGSizeMake(way.width * (p - 1), way.height * (p - 1));
    CGSize out = moves ? CGSizeZero : CGSizeMake(way.width * p, way.height * p);
    if (reveals)
        is(in, MIN(1, 2 * p), kCGBlendModeNormal);
    was(out, MIN(1, 2 - 2 * p), kCGBlendModeNormal);
    if (!reveals)
        is(in, MIN(1, 2 * p), kCGBlendModeNormal);
}

static _Thread_local CALayer *drawn_by_view; /* the layer whose transition a view is drawing */

/* A piece, and what it was before if it is in a transition. */
static void
draw_untinted(const Piece *piece, CGContextRef cg)
{
    CALayer *s = piece->layer;
    CATransition *t = s->_transition;
    if (!t || (drawn_by_view && (s->_model ?: s) == drawn_by_view)) {
        draw_part(s, piece, cg, CGSizeZero, 1, kCGBlendModeNormal);
        return;
    }
    CALayer *old = objc_getAssociatedObject(t, &transition_from_key);
    CALayer *had = old ? old->_mask : nil;
    if (old)
        old->_mask = (s->_model ?: s)->_mask; /* (the mask is of both: what it was before isn't kept) */
    draw_transition(t, s->_transitionAmount, s->_bounds.size, cg,
                    ^(CGSize by, CGFloat alpha, CGBlendMode mode) { draw_part(old, piece, cg, by, alpha, mode); },
                    ^(CGSize by, CGFloat alpha, CGBlendMode mode) { draw_part(s, piece, cg, by, alpha, mode); });
    if (old)
        old->_mask = had;
}

/* That, as of the time and in the colour of the copy it is in. */
static void
draw_placed(const Piece *piece, CGContextRef cg)
{
    CFTimeInterval now = drawn_for;
    drawn_for = piece->copy.time;
    if (piece->copied && piece->copy.tinted) {
        const float *c = piece->copy.color;
        CGColorRef color = CGColorCreateSRGB(c[0], c[1], c[2], 1);
        CAFilter *tint = [CAFilter filterWithType:@"multiplyColor"];
        [tint setValue:(id)color forKey:@"inputColor"];
        CGColorRelease(color);
        BOOL plain = c[0] >= 1 && c[1] >= 1 && c[2] >= 1;
        FinchCADrawFiltered(cg, plain ? @[] : @[ tint ], nil, c[3], ^(CGContextRef to) { draw_untinted(piece, to); });
    } else {
        draw_untinted(piece, cg);
    }
    drawn_for = now;
}

/*
 * A view's own layer in a transition: AppKit draws views, not their layers' trees, so it is asked for a picture of what
 * the view and those in it showed (what the hook returns is released here), and draws them itself for what they are now.
 */
__attribute__((visibility("default"))) CGImageRef (*FinchCALayerPicture)(CALayer *layer, CGRect *place);

typedef void (^FinchWas)(CGImageRef picture, CGRect place, CGSize by);

__attribute__((visibility("default"))) BOOL
FinchCADrawTransition(CALayer *layer, CGContextRef cg, CFTimeInterval time, FinchWas was, void (^is)(CGSize by))
{
    if (!layer->_animations[kCATransition] || drawn_by_view == layer)
        return NO;
    FinchLayerWillDraw(layer);
    CFTimeInterval outer = drawn_for;
    drawn_for = time;
    CALayer *p = as_drawn(layer);
    drawn_for = outer;
    CATransition *t = p->_transition;
    NSArray *picture = t ? objc_getAssociatedObject(t, &transition_picture_key) : nil;
    if (!picture)
        return NO;
    void (^draw)(CGFloat, CGBlendMode, dispatch_block_t) = ^(CGFloat alpha, CGBlendMode mode, dispatch_block_t what) {
        if (alpha <= 0)
            return;
        CGContextSaveGState(cg);
        CGContextSetAlpha(cg, alpha);
        CGContextSetBlendMode(cg, mode);
        CGContextBeginTransparencyLayer(cg, NULL);
        what();
        CGContextEndTransparencyLayer(cg);
        CGContextRestoreGState(cg);
    };
    draw_transition(t, p->_transitionAmount, p->_bounds.size, cg,
                    ^(CGSize by, CGFloat alpha, CGBlendMode mode) {
                        draw(alpha, mode, ^{ was((CGImageRef)picture[0], NSRectToCGRect([picture[1] rectValue]), by); });
                    },
                    ^(CGSize by, CGFloat alpha, CGBlendMode mode) {
                        draw(alpha, mode, ^{
                            CALayer *before = drawn_by_view;
                            drawn_by_view = layer;
                            is(by);
                            drawn_by_view = before;
                        });
                    });
    return YES;
}

/* Whether a tree is drawn into a space with y down that its layers don't know of. */
_Thread_local BOOL FinchDrawnMirrored;

/* A tree as it shows at a time: what a window or a CARenderer draws. */
__attribute__((visibility("default"))) void
FinchCALayerDraw(CALayer *layer, CGContextRef cg, CFTimeInterval time)
{
    FinchLayerWillDraw(layer);
    CFTimeInterval outer = drawn_for;
    BOOL outer_mirrored = FinchDrawnMirrored;
    CGAffineTransform m = CGContextGetCTM(cg);
    FinchDrawnMirrored = (m.a * m.d - m.b * m.c < 0) != layer->_f.viewFlipped;
    drawn_for = time;
    Piece root = {.layer = as_drawn(layer), .outer = CATransform3DIdentity, .copy.time = time};
    draw_placed(&root, cg);
    drawn_for = outer;
    FinchDrawnMirrored = outer_mirrored;
}

/* What a commit sends of a layer to other processes: its presentation, its contents drawn. */
CALayer *
FinchLayerAsDrawn(CALayer *layer, CFTimeInterval time)
{
    CFTimeInterval outer = drawn_for;
    drawn_for = time;
    if (layer->_f.needsDisplay)
        [layer display];
    CALayer *p = as_drawn(layer);
    if (p->_f.needsDisplay)
        [p display];
    drawn_for = outer;
    return p;
}

/* The box around what a layer draws, where it would be as a sublayer of another. */
CGRect
FinchLayerExtentUnder(CALayer *layer, CALayer *parent)
{
    return FinchTransformRect(to_parent_moved(layer, parent, CGSizeZero, NULL), extent_of(layer));
}

/* A layer drawn where it would be as a sublayer of another, which it needn't be. */
void
FinchLayerDrawUnder(CALayer *layer, CALayer *parent, CGContextRef cg)
{
    if (drawn_for) { /* (as the screen shows it: in perspective and in transition, too) */
        if (layer->_f.hidden || layer->_opacity <= 0)
            return;
        Piece piece = {.layer = layer, .parent = parent, .outer = CATransform3DIdentity, .copy = {.time = drawn_for}};
        piece.place = to_parent_moved(layer, parent, CGSizeZero, NULL);
        draw_placed(&piece, cg);
        return;
    }
    CGContextSaveGState(cg);
    CGContextConcatCTM(cg, to_parent(layer, parent));
    [layer _finchRenderInContext:cg];
    CGContextRestoreGState(cg);
}

/* The sublayers by zPosition, as they were `delay` ago (a replicator's further copies). */
- (void)_finchDrawSublayers:(CGContextRef)cg after:(CFTimeInterval)delay
{
    CFTimeInterval now = drawn_for;
    if (now) {
        drawn_for = now - delay;
        draw_together(self, CATransform3DIdentity, cg);
        drawn_for = now;
        return;
    }
    NSMutableArray *drawn = [NSMutableArray array];
    for (CALayer *s in (_model ?: self)->_sublayers)
        [drawn addObject:as_drawn(s)];
    /* (an app's own -renderInContext: has no space, and no depth to sort by, as Core Animation's) */
    /* (nor have a replicator's copies colours there) */
    CGAffineTransform flip = _f.geometryFlipped ? CGAffineTransformMake(1, 0, 0, -1, 0, CGRectGetMinY(_bounds) + CGRectGetMaxY(_bounds)) : CGAffineTransformIdentity;
    BOOL copies = [self isKindOfClass:[CAReplicatorLayer class]];
    Copy copy = {.transform = CATransform3DIdentity};
    for (NSInteger k = 0; copies ? find_copy(self, k, &copy) : k < 1; k++) {
        CGAffineTransform moved = CGAffineTransformConcat(CGAffineTransformConcat(flip, CATransform3DGetAffineTransform(copy.transform)), flip);
        for (CALayer *s in drawn) {
            CGContextSaveGState(cg);
            CGContextConcatCTM(cg, CGAffineTransformConcat(to_parent(s, self), moved));
            [s _finchRenderInContext:cg];
            CGContextRestoreGState(cg);
        }
    }
}

/* The layer in its own coordinates; the caller has placed them. Its filters, if it has any,
   change the layer and its sublayers as one picture. */
- (void)_finchRenderInContext:(CGContextRef)cg
{
    NSArray *filters = [self filters];
    id compositing = [self compositingFilter];
    if (_f.hidden || _opacity <= 0)
        return;
    if ([filters count] || compositing)
        FinchCADrawFiltered(cg, filters, compositing, 1, ^(CGContextRef c) { [self _finchRenderUnfilteredInContext:c]; });
    else
        [self _finchRenderUnfilteredInContext:cg];
}

- (void)_finchRenderUnfilteredInContext:(CGContextRef)cg
{
    if (_f.hidden || _opacity <= 0)
        return;
    CGContextSaveGState(cg);
    if (_shadowOpacity > 0 && _shadowColor) {
        CGColorRef sc = CGColorCreateCopyWithAlpha(_shadowColor, CGColorGetAlpha(_shadowColor) * _shadowOpacity);
        CGContextSetShadowWithColor(cg, _shadowOffset, _shadowRadius, sc);
        CGColorRelease(sc);
    }
    if (_opacity < 1)
        CGContextSetAlpha(cg, _opacity);
    /* A layer composites as a group only when it has to: partly transparent, casting a
       shadow, or masked. Otherwise it draws straight through (a group for every layer made
       each redraw of a layer-heavy window, SwiftUI's above all, cost a full blit per layer). */
    CALayer *mask = (_model ?: self)->_mask;
    BOOL group = _opacity < 1 || (_shadowOpacity > 0 && _shadowColor) || mask;
    if (group) {
        if ((_f.masksToBounds || (!_sublayers.count && ![self _finchDrawsOutside])) && !(_shadowOpacity > 0 && _shadowColor))
            CGContextBeginTransparencyLayerWithRect(cg, _bounds, NULL);
        else
            CGContextBeginTransparencyLayer(cg, NULL);
        CGContextSetShadowWithColor(cg, CGSizeZero, 0, NULL);
    }
    CGPathRef shape = _cornerRadius > 0 ? rounded(_bounds, _cornerRadius) : CGPathCreateWithRect(_bounds, NULL);
    if (_backgroundColor) {
        CGContextAddPath(cg, shape);
        CGContextSetFillColorWithColor(cg, _backgroundColor);
        CGContextFillPath(cg);
    }
    CGContextSaveGState(cg);
    if (_f.masksToBounds) {
        CGContextAddPath(cg, shape);
        CGContextClip(cg);
    }
    if (_f.needsDisplay)
        [self display];
    if (_fadeFrom && _fade < 1) {
        /* one under the other, which is solid where both are */
        [self _finchDrawContents:_fadeFrom in:cg];
        CGContextSaveGState(cg);
        CGContextSetAlpha(cg, _fade);
        [self _finchDrawContents:_contents in:cg];
        CGContextRestoreGState(cg);
    } else {
        [self _finchDrawContents:_contents in:cg];
    }
    [self _finchDrawContent:cg];
    [self _finchDrawSublayers:cg after:0];
    CGContextRestoreGState(cg);
    if (_borderWidth > 0 && _borderColor) {
        CGPathRef inner = _cornerRadius > 0
                              ? rounded(CGRectInset(_bounds, _borderWidth / 2, _borderWidth / 2), _cornerRadius - _borderWidth / 2)
                              : CGPathCreateWithRect(CGRectInset(_bounds, _borderWidth / 2, _borderWidth / 2), NULL);
        CGContextAddPath(cg, inner);
        CGContextSetStrokeColorWithColor(cg, _borderColor);
        CGContextSetLineWidth(cg, _borderWidth);
        CGContextStrokePath(cg);
        CGPathRelease(inner);
    }
    CGPathRelease(shape);
    if (mask) {
        mask = as_drawn(mask);
        /* the mask, in this layer's space, keeps what's under its opaque parts */
        CGContextSaveGState(cg);
        CGContextSetBlendMode(cg, kCGBlendModeDestinationIn);
        CGContextBeginTransparencyLayer(cg, NULL);
        CGContextConcatCTM(cg, to_super(mask));
        [mask _finchRenderInContext:cg];
        CGContextEndTransparencyLayer(cg);
        CGContextRestoreGState(cg);
    }
    if (group)
        CGContextEndTransparencyLayer(cg);
    CGContextRestoreGState(cg);
}

/* (another number each time it changes, that no other layer ever has) */
static void
stamp(CALayer *layer)
{
    static _Atomic uint64_t changes;
    layer->_stamp = ++changes;
}

- (uint64_t)_finchStamp { return _stamp; }
/* (whether its own drawing may go past its bounds) */
- (BOOL)_finchDrawsOutside { return NO; }
- (CGRect)_finchExtent { return _bounds; }

/* The sublayers of a replicator's second copy and further ones, where they aren't the first's. */
- (void)_finchSetCopies:(NSArray<NSArray<CALayer *> *> *)copies
{
    for (NSArray<CALayer *> *old in objc_getAssociatedObject(self, &copies_key))
        for (CALayer *s in old)
            s->_superlayer = nil;
    for (NSArray<CALayer *> *each in copies)
        for (CALayer *s in each)
            s->_superlayer = self;
    objc_setAssociatedObject(self, &copies_key, copies, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
- (CGFloat)_finchFade:(id *)from { return _fadeFrom && _fade < 1 ? *from = _fadeFrom, _fade : 1; }

- (void)_finchDrawContents:(id)contents in:(CGContextRef)cg
{
    /* (a surface's pixels where they are, without a copy) */
    IOSurfaceRef surface = contents ? FinchContentsSurface(contents) : NULL;
    CGImageRef pixels = surface ? FinchSurfaceCreateImage(surface, _f.opaque || [self contentsOpaque], [self _finchUntaggedSpace]) : NULL;
    if (surface)
        contents = [(id)pixels autorelease];
    if (contents && CFGetTypeID((CFTypeRef)contents) == CGImageGetTypeID()) {
        CGImageRef image = (CGImageRef)contents;
        CGSize size = CGSizeMake(CGImageGetWidth(image), CGImageGetHeight(image));
        CGRect part = _contentsRect, r = contents_rect(self, CGSizeMake(size.width * part.size.width, size.height * part.size.height));
        CGContextSaveGState(cg);
        if ([_magFilter isEqualToString:kCAFilterNearest])
            CGContextSetInterpolationQuality(cg, kCGInterpolationNone);
        if (!CGRectEqualToRect(part, CGRectMake(0, 0, 1, 1))) {
            /* the part of the image contentsRect says fills the place; the rest is cut away */
            if (!(part.size.width > 0) || !(part.size.height > 0)) {
                CGContextRestoreGState(cg);
                return;
            }
            CGContextClipToRect(cg, r);
            r = CGRectMake(r.origin.x - part.origin.x * r.size.width / part.size.width,
                           r.origin.y - part.origin.y * r.size.height / part.size.height,
                           r.size.width / part.size.width, r.size.height / part.size.height);
        }
        if ([self contentsAreFlipped]) {
            CGContextTranslateCTM(cg, 0, CGRectGetMinY(r) + CGRectGetMaxY(r));
            CGContextScaleCTM(cg, 1, -1);
        }
        FinchLayerDrawContentsImage(self, cg, r, image);
        CGContextRestoreGState(cg);
    } else if (contents && [contents respondsToSelector:@selector(CGImageForProposedRect:context:hints:)]) {
        CGRect r = _bounds;
        CGImageRef image = [contents CGImageForProposedRect:&r context:nil hints:nil];
        if (image)
            CGContextDrawImage(cg, contents_rect(self, CGSizeMake(CGImageGetWidth(image), CGImageGetHeight(image))), image);
    }
}

/* What a subclass draws itself, without contents (a shape, a gradient), over the contents and under the sublayers. */
- (void)_finchDrawContent:(CGContextRef)cg {}

- (void)renderInContext:(CGContextRef)ctx
{
    [self _finchRenderInContext:ctx];
}

#pragma mark Actions and animations

+ (id<CAAction>)defaultActionForKey:(NSString *)event { return nil; }

static BOOL
is_one_of(const char *const *names, NSString *key)
{
    for (; *names; names++)
        if (!strcmp(*names, [key UTF8String]))
            return YES;
    return NO;
}

/* What a change does by itself: animate from what shows, or make a transition. */
static id
default_action(CALayer *l, NSString *key)
{
    static const char *const animated[] = {"bounds", "position", "zPosition", "anchorPoint", "anchorPointZ", "transform", "sublayerTransform",
        "contents", "contentsRect", "contentsCenter", "contentsScale", "opacity", "backgroundColor", "borderColor", "borderWidth", "cornerRadius",
        "shadowColor", "shadowOpacity", "shadowOffset", "shadowRadius",
        "fillColor", "strokeColor", "strokeStart", "strokeEnd", "lineWidth", "miterLimit", "lineDashPhase",
        "colors", "locations", "startPoint", "endPoint", "fontSize", "foregroundColor",
        "instanceCount", "instanceDelay", "instanceTransform", "instanceColor", "instanceRedOffset", "instanceGreenOffset", "instanceBlueOffset",
        "instanceAlphaOffset", "birthRate", "lifetime", "emitterPosition", "emitterZPosition", "emitterDepth", "emitterSize", "velocity", "scale",
        "spin", NULL};
    static const char *const transitions[] = {"hidden", "sublayers", "masksToBounds", "mask", "maskedCorners", "geometryFlipped", "filters",
        "backgroundFilters", "compositingFilter", NULL};
    if (!l->_f.committed)
        return nil;
    if (is_one_of(transitions, key))
        return [CATransition animation];
    if (!is_one_of(animated, key) || ![l respondsToSelector:NSSelectorFromString(key)])
        return nil;
    id now = [[l presentationLayer] valueForKey:key];
    if (!now && ![key isEqualToString:@"contents"])
        return nil;
    CABasicAnimation *a = [CABasicAnimation animationWithKeyPath:key];
    [a setFromValue:now];
    [a setFillMode:kCAFillModeBackwards];
    [a setTimingFunction:[CATransaction animationTimingFunction] ?: [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionDefault]];
    return a;
}

/* As Core Animation's: the delegate, the actions dictionary, the style, then the class. */
- (id<CAAction>)actionForKey:(NSString *)event
{
    if ([(id)_delegate respondsToSelector:@selector(actionForLayer:forKey:)]) {
        id a = [_delegate actionForLayer:self forKey:event];
        if (a)
            return a == [NSNull null] ? nil : a;
    }
    id a = _actions[event];
    if (a)
        return a == [NSNull null] ? nil : a;
    a = _style[@"actions"][event];
    if (a)
        return a == [NSNull null] ? nil : a;
    a = [[self class] defaultActionForKey:event];
    return a ?: default_action(self, event);
}

- (void)addAnimation:(CAAnimation *)anim forKey:(NSString *)key
{
    if (!anim)
        return;
    if (!_animations) {
        _animations = [[NSMutableDictionary alloc] init];
        _animationKeys = [[NSMutableArray alloc] init];
    }
    if ([anim isKindOfClass:[CATransition class]])
        key = kCATransition;
    if (!key)
        key = [NSString stringWithFormat:@"finch.%p", anim];
    CAAnimation *copy = [[anim copy] autorelease];
    if (![copy duration])
        [copy setDuration:[CATransaction animationDuration]];
    FinchLayerLock();
    CAAnimation *old = [[_animations[key] retain] autorelease];
    if (old)
        [_animationKeys removeObject:key];
    [_animationKeys addObject:key];
    _animations[key] = copy;
    if ([copy isKindOfClass:[CATransition class]] && !_superlayer && FinchCALayerPicture) {
        /* (what the view showed last, before the changes that are about to show) */
        CGRect place = CGRectZero;
        CGImageRef picture = FinchCALayerPicture(self, &place);
        if (picture)
            objc_setAssociatedObject(copy, &transition_picture_key, @[ (id)picture, [NSValue valueWithRect:NSRectFromCGRect(place)] ], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        CGImageRelease(picture);
    }
    FinchLayerLock();
    CAAnimation *old = [[_animations[key] retain] autorelease];
    if (old)
        [_animationKeys removeObject:key];
    [_animationKeys addObject:key];
    _animations[key] = copy;
    if (old)
        FinchAnimationRemoved(self, old);
    FinchAnimationAdded(self, copy, key);
    FinchLayerUnlock();
}

/* An animation that is over, or never could play. */
- (void)_finchForget:(CAAnimation *)animation key:(NSString *)key
{
    if (_animations[key] != animation)
        return;
    [_animations removeObjectForKey:key];
    [_animationKeys removeObject:key];
}

- (CAAnimation *)animationForKey:(NSString *)key { return _animations[key]; }
- (NSArray<NSString *> *)animationKeys { return [_animationKeys count] ? [[_animationKeys copy] autorelease] : nil; }

- (void)removeAnimationForKey:(NSString *)key
{
    CAAnimation *a = [[_animations[key] retain] autorelease];
    if (!a)
        return;
    FinchLayerLock();
    [_animations removeObjectForKey:key];
    [_animationKeys removeObject:key];
    FinchAnimationRemoved(self, a);
    FinchLayerUnlock();
    changed(self);
}

- (void)removeAllAnimations
{
    for (NSString *key in [[_animationKeys copy] autorelease])
        [self removeAnimationForKey:key];
}

#pragma mark CAMediaTiming (a layer's own timing)

- (CFTimeInterval)beginTime { return _timing.beginTime; }
- (void)setBeginTime:(CFTimeInterval)v
{
    _timing.beginTime = v;
    if (_f.committed)
        FinchLayerNeedsCommit(self);
}
- (CFTimeInterval)timeOffset { return _timing.timeOffset; }
- (void)setTimeOffset:(CFTimeInterval)v
{
    _timing.timeOffset = v;
    if (_f.committed)
        FinchLayerNeedsCommit(self);
}
- (CFTimeInterval)duration { return _timing.duration; }
- (void)setDuration:(CFTimeInterval)v
{
    _timing.duration = v;
    if (_f.committed)
        FinchLayerNeedsCommit(self);
}
- (CFTimeInterval)repeatDuration { return _timing.repeatDuration; }
- (void)setRepeatDuration:(CFTimeInterval)v
{
    _timing.repeatDuration = v;
    if (_f.committed)
        FinchLayerNeedsCommit(self);
}
- (float)speed { return _timing.speed; }
- (void)setSpeed:(float)v
{
    _timing.speed = v;
    if (_f.committed)
        FinchLayerNeedsCommit(self);
}
- (float)repeatCount { return _timing.repeatCount; }
- (void)setRepeatCount:(float)v
{
    _timing.repeatCount = v;
    if (_f.committed)
        FinchLayerNeedsCommit(self);
}
- (BOOL)autoreverses { return _autoreverses; }
- (void)setAutoreverses:(BOOL)f { _autoreverses = f; }
- (CAMediaTimingFillMode)fillMode { return _fillMode; }
- (void)setFillMode:(CAMediaTimingFillMode)m { [_fillMode autorelease], _fillMode = [m copy]; }

@end
