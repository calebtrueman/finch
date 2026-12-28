/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * CAContext and CALayerHost: a layer tree of one process shown in a layer of another
 * (docs/design/QUARTZCORE.md, "Showing another process's layers").
 *
 * A context's process describes its tree at each commit: the layers as they show at that
 * moment (animations applied), with what they draw, and their contents as IOSurfaces. The
 * window server's broker (userland/WindowServer/contexts.cpp) hands the description and the
 * surfaces to the processes that show the context. There the description becomes layers
 * again, which a CALayerHost draws inside itself whenever its own tree draws. A new tree
 * takes the old one's place whole, on the main thread, and has the host draw again.
 *
 * Surfaces aren't copied. The context's process holds a use count on those of every commit
 * until the broker says nobody shows it, and a host's process on those it shows, so
 * IOSurfaceIsInUse tells the app what it may draw in next.
 *
 * A context shown in its own process takes the same way but for the broker.
 */
#import "CAPlay_Finch.h"
#import <objc/runtime.h>
#include <pthread.h>
#include "../WindowServer/FinchRSProtocol.h"

#define CA_EXPORT __attribute__((visibility("default")))

CA_EXPORT NSString *const kCAContextCIFilterBehavior = @"CIFilterBehavior";

@interface CALayerHost : CALayer
@property (nonatomic) uint32_t contextId;
@property (nonatomic) BOOL inheritsSecurity;
@property (nonatomic) BOOL preservesFlip;
- (void)_finchSetWithin:(uint32_t)contextId;   /* it is in that context's tree, made here from its description */
- (uint32_t)_finchWithin;
- (void)_finchJoin;
@end
@class FinchTree;

@interface CAContext : NSObject
+ (instancetype)localContext;
+ (instancetype)localContextWithOptions:(NSDictionary *)options;
+ (instancetype)remoteContext;
+ (instancetype)remoteContextWithOptions:(NSDictionary *)options;
+ (instancetype)contextWithCGSConnection:(int)cid options:(NSDictionary *)options;
+ (NSArray<CAContext *> *)allContexts;
+ (CAContext *)contextWithId:(uint32_t)contextId;
@property (retain) CALayer *layer;
@property (readonly) uint32_t contextId;
@property (readonly) BOOL valid;
@property (readonly) NSDictionary *options;
@property (getter=isSecure) BOOL secure;
@property float level;
@property CGColorSpaceRef colorSpace;
- (void)invalidate;
- (mach_port_t)createFencePort;
- (void)setFencePort:(mach_port_t)port;
- (void)setFencePort:(mach_port_t)port commitHandler:(void (^)(void))handler;
- (void)invalidateFences;
- (FinchTree *)_finchLastTree;
@end

/* What a commit shows, in a process that shows it. Its surfaces are in use while it is there. */
@interface FinchTree : NSObject {
@public
    CALayer *root;
    NSArray *surfaces, *hosts;   /* the CALayerHosts in it */
}
@end
@implementation FinchTree
- (void)dealloc
{
    [root release];
    for (id s in surfaces)
        IOSurfaceDecrementUseCount((IOSurfaceRef)s);
    [surfaces release];
    [hosts release];
    [super dealloc];
}
@end

/* A context this process shows: one for all its hosts. */
@interface FinchHosted : NSObject {
@public
    uint32_t contextId;
    FinchTree *tree;
    CFMutableSetRef hosts;   /* CALayerHosts, which take themselves out */
    BOOL subscribed, telling;
}
@end
@implementation FinchHosted
- (void)dealloc
{
    [tree release];
    if (hosts) CFRelease(hosts);
    [super dealloc];
}
@end

/* (all of these behind FinchLayerLock) */
static NSMutableDictionary<NSNumber *, FinchHosted *> *hosted;
static CFMutableDictionaryRef contexts_by_id, contexts_by_root;   /* unretained */

static CAContext *
context_with_id(uint32_t contextId)
{
    return contexts_by_id ? (CAContext *)CFDictionaryGetValue(contexts_by_id, (void *)(uintptr_t)contextId) : nil;
}

/* (one whose last reference has gone, and that waits for the lock to say so, isn't given out) */
@interface NSObject (FinchTryRetain)
- (BOOL)_tryRetain;
@end
static CAContext *
context_kept(CAContext *c)
{
    return c && [(id)c _tryRetain] ? [c autorelease] : nil;
}

static FinchTree *decode_tree(NSData *data, NSArray *surfaces, uint32_t contextId);
static void show_tree(uint32_t contextId, FinchTree *tree);
static void context_released(uint32_t contextId, uint64_t sequence);
static void context_hosted(uint32_t contextId, BOOL flag);

#pragma mark - The broker

static mach_port_t broker, inbox;
static dispatch_queue_t queue;

/* A surface comes with every commit that shows it, under the same name while this process has it:
   kept for a few commits, so that an app going round its buffers isn't mapping them each time. */
@interface FinchKept : NSObject {
@public
    id surface;
    uint64_t used;
}
@end
@implementation FinchKept
- (void)dealloc
{
    [surface release];
    [super dealloc];
}
@end
static NSMutableDictionary<NSNumber *, FinchKept *> *kept;
static uint64_t updates;

static id
surface_from_port(mach_port_t port)
{
    if (!MACH_PORT_VALID(port))
        return nil;
    FinchKept *k = kept[@(port)];
    if (!k) {
        IOSurfaceRef s = IOSurfaceLookupFromMachPort(port);
        if (!s)
            return nil;
        k = [[[FinchKept alloc] init] autorelease];
        k->surface = (id)s;
        kept[@(port)] = k;
    }
    k->used = updates;
    return k->surface;
}

static NSMutableArray *arriving;   /* the batch so far: @[ID, tree or null] */
static NSMutableArray *ahead;      /* surfaces that came ahead of a commit, */
static uint32_t ahead_context;     /* this one's */
static uint64_t ahead_sequence;

/* A message's surfaces, after those that came ahead of it. */
static void
add_surfaces(FRSMessage *m)
{
    if (!ahead)
        ahead = [[NSMutableArray alloc] init];
    if (ahead_context != m->context || ahead_sequence != m->sequence)
        [ahead removeAllObjects];
    ahead_context = m->context;
    ahead_sequence = m->sequence;
    for (uint32_t i = 0; i < m->count; i++)
        [ahead addObject:surface_from_port(m->ports[i].name) ?: [NSNull null]];
}

static void
received(FRSMessage *m)
{
    switch (m->head.msgh_id) {
    case FRS_RELEASED:
        context_released(m->context, m->sequence);
        return;
    case FRS_HOSTED:
        context_hosted(m->context, m->flags != 0);
        return;
    case FRS_SURFACES:
        add_surfaces(m);
        return;
    case FRS_UPDATE:
        break;
    default:
        return;
    }
    updates++;
    id tree = [NSNull null];
    if (!(m->flags & FRS_GONE)) {
        add_surfaces(m);
        NSArray *surfaces = [[ahead copy] autorelease];
        [ahead removeAllObjects];
        NSData *data = [NSData dataWithBytesNoCopy:m->data.address ?: (void *)"" length:m->data.size freeWhenDone:NO];
        if ([surfaces count] == m->surfaces)
            tree = decode_tree(data, surfaces, m->context) ?: tree;
        /* (none that could be out of use yet: as many commits as apps have buffers) */
        for (NSNumber *port in [kept allKeys])
            if (kept[port]->used + 8 < updates)
                [kept removeObjectForKey:port];
    }
    if (!arriving)
        arriving = [[NSMutableArray alloc] init];
    [arriving addObject:@[ @(m->context), tree ]];
    if (m->remaining)
        return;
    /* the whole batch at once, between two drawings */
    NSArray *batch = arriving;
    arriving = nil;
    uint32_t number = m->batch;
    dispatch_async(dispatch_get_main_queue(), ^{
        @autoreleasepool {
            for (NSArray *each in batch)
                show_tree([each[0] unsignedIntValue], each[1] == [NSNull null] ? nil : each[1]);
            [batch release];
        }
        FRSMessage ack;
        FRSPrepare(&ack, FRS_ACK);
        ack.batch = number;
        FRSSend(&ack, broker, MACH_PORT_NULL, 1000);
    });
}

static mach_port_t
the_broker(void)
{
    static pthread_mutex_t m = PTHREAD_MUTEX_INITIALIZER;
    pthread_mutex_lock(&m);
    if (!broker && mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &inbox) == KERN_SUCCESS) {
        mach_port_limits_t limits = {MACH_PORT_QLIMIT_MAX};
        mach_port_set_attributes(mach_task_self(), inbox, MACH_PORT_LIMITS_INFO, (mach_port_info_t)&limits, MACH_PORT_LIMITS_INFO_COUNT);
        broker = FRSConnect(inbox);
        if (broker) {
            queue = dispatch_queue_create("org.finch.layer-contexts", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0));
            kept = [[NSMutableDictionary alloc] init];
            dispatch_source_t source = dispatch_source_create(DISPATCH_SOURCE_TYPE_MACH_RECV, inbox, 0, queue);
            dispatch_source_set_event_handler(source, ^{
                FRSReceived r;
                while (mach_msg(&r.m.head, MACH_RCV_MSG | MACH_RCV_TIMEOUT, 0, sizeof r, inbox, 0, MACH_PORT_NULL) == KERN_SUCCESS) {
                    @autoreleasepool {
                        if (FRSValid(&r.m))
                            received(&r.m);
                    }
                    mach_msg_destroy(&r.m.head);
                }
            });
            dispatch_resume(source);
        } else {
            mach_port_mod_refs(mach_task_self(), inbox, MACH_PORT_RIGHT_RECEIVE, -1);
        }
    }
    mach_port_t b = broker;
    pthread_mutex_unlock(&m);
    return b;
}

/* The port of a render server by its name (NULL: the default, here the window server's service for layers),
   the caller's to release. */
CA_EXPORT mach_port_t CARenderServerGetServerPort(const char *name);

mach_port_t
CARenderServerGetServerPort(const char *name)
{
    if (!name || !strcmp(name, FRS_SERVICE))
        return FRSLookUp();
    mach_port_t port = MACH_PORT_NULL;
    return bootstrap_look_up(bootstrap_port, name, &port) == KERN_SUCCESS ? port : MACH_PORT_NULL;
}

/* Frees what is only kept to be used again: here, other processes' surfaces that nothing shows. (A layer's
   own drawing goes with the layer.) They are gone when it returns. */
CA_EXPORT void CABackingStoreCollectBlocking(void);

void
CABackingStoreCollectBlocking(void)
{
    if (queue) /* (a process that has shown another's) */
        dispatch_sync(queue, ^{ @autoreleasepool { [kept removeAllObjects]; } });
}

static void
tell_broker(uint32_t type, uint32_t contextId)
{
    if (!broker)
        return;
    FRSMessage m;
    FRSPrepare(&m, type);
    m.context = contextId;
    FRSSend(&m, broker, MACH_PORT_NULL, 1000);
}

#pragma mark - Describing a tree

/* A layer in the description: a word of which fields follow, then those, in this order. */
enum {
    kBounds = 1 << 0, kPosition = 1 << 1, kAnchor = 1 << 2, kZPosition = 1 << 3, kTransform = 1 << 4, kSublayerTransform = 1 << 5,
    kOpacity = 1 << 6, kBackground = 1 << 7, kBorder = 1 << 8, kCorners = 1 << 9, kShadow = 1 << 10, kContents = 1 << 11,
    kContentsRect = 1 << 12, kGravity = 1 << 13, kContentsScale = 1 << 14, kFade = 1 << 15, kSwizzle = 1 << 16, kMultiply = 1 << 17,
    kDrawn = 1 << 18, kMask = 1 << 19, kSublayers = 1 << 20, kKind = 1 << 21, kAnchorZ = 1 << 22, kTransition = 1 << 23,
    /* flags, with nothing after */
    kHidden = 1 << 24, kMasks = 1 << 25, kFlipped = 1 << 26, kOpaque = 1 << 27, kNearest = 1 << 28, kOneSided = 1 << 29,
};
enum { kShape = 1, kGradient, kReplicator, kCopies, kHost, kSpace };
enum { kDeepest = 256, kMostLayers = 200000 };

@interface NSObject (FinchContentsImage)
- (CGImageRef)CGImageForProposedRect:(CGRect *)rect context:(id)context hints:(NSDictionary *)hints;
@end

@interface CALayer (FinchContents)
- (NSString *)contentsSwizzle;
- (void)setContentsSwizzle:(NSString *)s;
- (CGColorRef)contentsMultiplyColor;
- (void)setContentsMultiplyColor:(CGColorRef)c;
@end

typedef struct {
    NSMutableData *data;
    NSMutableArray *surfaces;
    CAContext *context;
    CFTimeInterval time;
} Writer;

static void put(Writer *w, const void *p, size_t n) { [w->data appendBytes:p length:n]; }
static void put_word(Writer *w, uint32_t v) { put(w, &v, sizeof v); }
static void put_number(Writer *w, double v) { put(w, &v, sizeof v); }

static void
put_color(Writer *w, CGColorRef c)
{
    static CGColorSpaceRef srgb;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ srgb = CGColorSpaceCreateWithName(kCGColorSpaceExtendedSRGB); });
    CGColorRef m = c ? CGColorCreateCopyByMatchingToColorSpace(srgb, kCGRenderingIntentDefault, c, NULL) : NULL;
    double v[4] = {0, 0, 0, 0};
    if (m && CGColorGetNumberOfComponents(m) == 4)
        for (int i = 0; i < 4; i++) v[i] = CGColorGetComponents(m)[i];
    CGColorRelease(m);
    put(w, v, sizeof v);
}

static void
put_string(Writer *w, NSString *s)
{
    const char *u = [s UTF8String] ?: "";
    uint32_t n = (uint32_t)strlen(u);
    put_word(w, n);
    put(w, u, n);
}

static void
put_path(Writer *w, CGPathRef path)
{
    __block uint32_t n = 0;
    NSUInteger at = [w->data length];
    put_word(w, 0);
    if (path)
        CGPathApplyWithBlock(path, ^(const CGPathElement *e) {
            static const int points[] = {1, 1, 2, 3, 0};
            put_word(w, (uint32_t)e->type);
            put(w, e->points, (size_t)points[e->type] * sizeof(CGPoint));
            n++;
        });
    [w->data replaceBytesInRange:NSMakeRange(at, sizeof n) withBytes:&n];
}

static uint32_t
surface_index(Writer *w, IOSurfaceRef s)
{
    NSUInteger i = [w->surfaces indexOfObjectIdenticalTo:(id)s];
    if (i == NSNotFound) {
        i = [w->surfaces count];
        [w->surfaces addObject:(id)s];
    }
    return (uint32_t)i;
}

static CGContextRef
context_over(IOSurfaceRef s)
{
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef cg = CGBitmapContextCreate(IOSurfaceGetBaseAddress(s), IOSurfaceGetWidth(s), IOSurfaceGetHeight(s), 8, IOSurfaceGetBytesPerRow(s), space,
                                            kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    CGColorSpaceRelease(space);
    return cg;
}

static IOSurfaceRef
new_surface(size_t width, size_t height)
{
    IOSurfaceRef s = IOSurfaceCreate((CFDictionaryRef)@{(id)kIOSurfaceWidth : @(width), (id)kIOSurfaceHeight : @(height),
                                                        (id)kIOSurfaceBytesPerElement : @4, (id)kIOSurfacePixelFormat : @((uint32_t)'BGRA')});
    if (s)
        IOSurfaceSetValue(s, CFSTR("IOSurfaceColorSpace"), kCGColorSpaceSRGB);
    return s;
}

@interface CAContext (FinchPrivate)
- (void)_finchSend;
- (IOSurfaceRef)_finchSurfaceForKey:(id)key make:(IOSurfaceRef (^)(void))make;
@end

/* Contents as a surface: the app's own, or a copy of an image, made once while the layers have it. */
static IOSurfaceRef
surface_of(Writer *w, id contents)
{
    IOSurfaceRef s = FinchContentsSurface(contents);
    if (s)
        return s;
    return [w->context _finchSurfaceForKey:[NSValue valueWithPointer:contents] make:^IOSurfaceRef {
        CGImageRef image = NULL;
        if (CFGetTypeID((CFTypeRef)contents) == CGImageGetTypeID())
            image = (CGImageRef)contents;
        else if ([contents respondsToSelector:@selector(CGImageForProposedRect:context:hints:)])
            image = [contents CGImageForProposedRect:NULL context:nil hints:nil];
        if (!image)
            return NULL;
        IOSurfaceRef made = new_surface(CGImageGetWidth(image), CGImageGetHeight(image));
        CGContextRef cg = made ? context_over(made) : NULL;
        if (cg)
            CGContextDrawImage(cg, CGRectMake(0, 0, CGImageGetWidth(image), CGImageGetHeight(image)), image);
        CGContextRelease(cg);
        /* (what the key points to stays while the surface does) */
        if (made)
            objc_setAssociatedObject((id)made, &new_surface, contents, OBJC_ASSOCIATION_RETAIN);
        return made;
    }];
}

/* What a layer draws of itself that can't be described (text, OpenGL), within its bounds. */
static IOSurfaceRef
drawing_of(Writer *w, CALayer *l, CALayer *p)
{
    CGRect b = p.bounds;
    CGFloat scale = p.contentsScale > 0 ? p.contentsScale : 1;
    CGFloat width = ceil(b.size.width * scale), height = ceil(b.size.height * scale);
    if (!(width >= 1) || !(height >= 1) || width > 16384 || height > 16384)
        return NULL;
    IOSurfaceRef (^make)(void) = ^IOSurfaceRef {
        IOSurfaceRef s = new_surface((size_t)width, (size_t)height);
        CGContextRef cg = s ? context_over(s) : NULL;
        if (cg) {
            CGContextScaleCTM(cg, width / b.size.width, height / b.size.height);
            CGContextTranslateCTM(cg, -b.origin.x, -b.origin.y);
            [p _finchDrawContent:cg];
        }
        CGContextRelease(cg);
        return s;
    };
    if (p != l)   /* (animated: anew each time) */
        return (IOSurfaceRef)[(id)make() autorelease];
    return [w->context _finchSurfaceForKey:[NSString stringWithFormat:@"%llu %g %g %g %d", [l _finchStamp], width, height,
                                                                      scale, [l contentsAreFlipped]] make:make];
}

static BOOL
is_playing(CALayer *l)
{
    if ([[l _finchAnimationKeys] count])
        return YES;
    for (CALayer *s in l.sublayers)
        if (is_playing(s))
            return YES;
    return NO;
}

static BOOL describe(Writer *w, CALayer *l, int depth);

static void
describe_sublayers(Writer *w, CALayer *l, int depth)
{
    uint32_t n = 0;
    NSUInteger at = [w->data length];
    put_word(w, 0);
    for (CALayer *s in l.sublayers)
        n += describe(w, s, depth + 1);
    [w->data replaceBytesInRange:NSMakeRange(at, sizeof n) withBytes:&n];
}

/* A layer and those under it as they show now; nothing (NO) of one that doesn't. */
static BOOL
describe(Writer *w, CALayer *l, int depth)
{
    CALayer *p = FinchLayerAsDrawn(l, w->time);
    if (depth && (p.hidden || p.opacity <= 0))
        return NO;
    if (depth > kDeepest)
        return NO;
    static IMP plain;
    if (!plain)
        plain = class_getMethodImplementation([CALayer class], @selector(_finchDrawContent:));

    uint32_t kind = 0;
    IOSurfaceRef drawn = NULL;
    BOOL host = [p isKindOfClass:[CALayerHost class]], replicates = [p isKindOfClass:[CAReplicatorLayer class]];
    if (host) kind = kHost;
    else if ([p isKindOfClass:[CAShapeLayer class]]) kind = kShape;
    else if ([p isKindOfClass:[CAGradientLayer class]]) kind = kGradient;
    else if (replicates && [(CAReplicatorLayer *)p instanceCount] > 1)
        kind = [(CAReplicatorLayer *)p instanceDelay] != 0 && is_playing(l) ? kCopies : kReplicator;
    else if ([p isKindOfClass:[CATransformLayer class]]) kind = kSpace;
    else if (!replicates && class_getMethodImplementation(object_getClass(p), @selector(_finchDrawContent:)) != plain)
        drawn = drawing_of(w, l, p);

    CGRect bounds = p.bounds, part = p.contentsRect;
    CGPoint position = p.position, anchor = p.anchorPoint;
    CATransform3D transform = p.transform, sublayer = p.sublayerTransform;
    id contents = p.contents, from = nil;
    CGFloat fade = [p _finchFade:&from];
    IOSurfaceRef surface = contents ? surface_of(w, contents) : NULL, old = from ? surface_of(w, from) : NULL;
    CALayer *mask = l.mask, *before = nil;
    CGFloat gone = 0;
    CATransition *transition = [p _finchTransitionFrom:&before amount:&gone];

    uint32_t fields = 0;
    if (!CGRectEqualToRect(bounds, CGRectZero)) fields |= kBounds;
    if (!CGPointEqualToPoint(position, CGPointZero)) fields |= kPosition;
    if (!CGPointEqualToPoint(anchor, CGPointMake(0.5, 0.5))) fields |= kAnchor;
    if (p.zPosition != 0) fields |= kZPosition;
    if (!CATransform3DIsIdentity(transform)) fields |= kTransform;
    if (!CATransform3DIsIdentity(sublayer)) fields |= kSublayerTransform;
    if (p.opacity != 1) fields |= kOpacity;
    if (p.backgroundColor) fields |= kBackground;
    if (p.borderWidth > 0 && p.borderColor) fields |= kBorder;
    if (p.cornerRadius > 0) fields |= kCorners;
    if (p.shadowOpacity > 0 && p.shadowColor) fields |= kShadow;
    if (surface) fields |= kContents;
    if (surface && !CGRectEqualToRect(part, CGRectMake(0, 0, 1, 1))) fields |= kContentsRect;
    if (surface && ![p.contentsGravity isEqualToString:kCAGravityResize]) fields |= kGravity;
    if (p.contentsScale != 1) fields |= kContentsScale;
    if (old) fields |= kFade;
    if (surface && ![[p contentsSwizzle] isEqualToString:@"RGBA"] && [p contentsSwizzle]) fields |= kSwizzle;
    if (surface && [p contentsMultiplyColor]) fields |= kMultiply;
    if (drawn) fields |= kDrawn;
    if (mask) fields |= kMask;
    if ([l.sublayers count]) fields |= kSublayers;
    if (kind) fields |= kKind;
    if (p.anchorPointZ != 0) fields |= kAnchorZ;
    if (transition) fields |= kTransition;
    if (!p.doubleSided) fields |= kOneSided;
    if (p.hidden) fields |= kHidden;
    if (p.masksToBounds) fields |= kMasks;
    if (p.geometryFlipped) fields |= kFlipped;
    if (p.opaque || [p contentsOpaque]) fields |= kOpaque;
    if ([p.magnificationFilter isEqualToString:kCAFilterNearest]) fields |= kNearest;

    put_word(w, fields);
    if (fields & kBounds) put(w, &bounds, sizeof bounds);
    if (fields & kPosition) put(w, &position, sizeof position);
    if (fields & kAnchor) put(w, &anchor, sizeof anchor);
    if (fields & kZPosition) put_number(w, p.zPosition);
    if (fields & kTransform) put(w, &transform, sizeof transform);
    if (fields & kSublayerTransform) put(w, &sublayer, sizeof sublayer);
    if (fields & kOpacity) put_number(w, p.opacity);
    if (fields & kBackground) put_color(w, p.backgroundColor);
    if (fields & kBorder) put_number(w, p.borderWidth), put_color(w, p.borderColor);
    if (fields & kCorners) put_number(w, p.cornerRadius), put_word(w, (uint32_t)p.maskedCorners);
    if (fields & kShadow)
        put_number(w, p.shadowOpacity), put_number(w, p.shadowRadius), put_number(w, p.shadowOffset.width), put_number(w, p.shadowOffset.height),
            put_color(w, p.shadowColor);
    if (fields & kContents) put_word(w, surface_index(w, surface));
    if (fields & kContentsRect) put(w, &part, sizeof part);
    if (fields & kGravity) put_string(w, p.contentsGravity);
    if (fields & kContentsScale) put_number(w, p.contentsScale);
    if (fields & kFade) put_word(w, surface_index(w, old)), put_number(w, fade);
    if (fields & kSwizzle) put_string(w, [p contentsSwizzle]);
    if (fields & kMultiply) put_color(w, [p contentsMultiplyColor]);
    if (fields & kDrawn) put_word(w, surface_index(w, drawn));
    if (fields & kMask) {
        /* (one that is hidden masks all) */
        NSUInteger at = [w->data length];
        uint32_t there = 0;
        put_word(w, 0);
        there = describe(w, mask, depth + 1);
        [w->data replaceBytesInRange:NSMakeRange(at, sizeof there) withBytes:&there];
    }
    if (fields & kSublayers) describe_sublayers(w, l, depth);
    if (fields & kAnchorZ) put_number(w, p.anchorPointZ);
    if (fields & kTransition) {
        put_string(w, transition.type), put_string(w, transition.subtype ?: @""), put_number(w, gone);
        /* (what it was, kept since: nothing, if that showed nothing) */
        NSUInteger at = [w->data length];
        uint32_t there = 0;
        put_word(w, 0);
        there = before && describe(w, before, depth + 1);
        [w->data replaceBytesInRange:NSMakeRange(at, sizeof there) withBytes:&there];
    }
    if (!kind)
        return YES;
    put_word(w, kind);
    if (kind == kHost) {
        put_word(w, [(CALayerHost *)p contextId]);
        put_word(w, [(CALayerHost *)p preservesFlip]);
    } else if (kind == kShape) {
        CAShapeLayer *s = (CAShapeLayer *)p;
        put_path(w, s.path);
        put_word(w, (s.fillColor ? 1 : 0) | (s.strokeColor ? 2 : 0));
        put_color(w, s.fillColor);
        put_color(w, s.strokeColor);
        put_string(w, s.fillRule);
        put_string(w, s.lineCap);
        put_string(w, s.lineJoin);
        put_number(w, s.lineWidth);
        put_number(w, s.miterLimit);
        put_number(w, s.strokeStart);
        put_number(w, s.strokeEnd);
        put_number(w, s.lineDashPhase);
        put_word(w, (uint32_t)[s.lineDashPattern count]);
        for (NSNumber *n in s.lineDashPattern) put_number(w, [n doubleValue]);
    } else if (kind == kGradient) {
        CAGradientLayer *g = (CAGradientLayer *)p;
        CGPoint ends[2] = {g.startPoint, g.endPoint};
        put(w, ends, sizeof ends);
        put_string(w, g.type);
        put_word(w, (uint32_t)[g.colors count]);
        for (id c in g.colors) put_color(w, (CGColorRef)c);
        put_word(w, (uint32_t)[g.locations count]);
        for (NSNumber *n in g.locations) put_number(w, [n doubleValue]);
    } else if (kind != kSpace) {
        CAReplicatorLayer *r = (CAReplicatorLayer *)p;
        CATransform3D step = r.instanceTransform;
        uint32_t copies = (uint32_t)MIN(r.instanceCount, 10000);
        put_word(w, copies);
        put(w, &step, sizeof step);
        put_color(w, r.instanceColor);
        put_number(w, r.instanceRedOffset), put_number(w, r.instanceGreenOffset), put_number(w, r.instanceBlueOffset), put_number(w, r.instanceAlphaOffset);
        put_word(w, r.preservesDepth);
        if (kind == kCopies) {
            /* each copy as it was so long ago */
            CFTimeInterval now = w->time;
            for (uint32_t i = 1; i < copies; i++) {
                w->time = now - r.instanceDelay * i;
                describe_sublayers(w, l, depth);
            }
            w->time = now;
        }
    }
    return YES;
}

#pragma mark - A tree from its description

/* What a described layer is here, if no other kind: one that may also have a drawing of its own. */
@interface FinchRemoteLayer : CALayer {
@public
    IOSurfaceRef _drawing;
    CGColorSpaceRef _space;
}
@end
@implementation FinchRemoteLayer
- (void)dealloc
{
    if (_drawing) CFRelease(_drawing);
    CGColorSpaceRelease(_space);
    [super dealloc];
}
- (CGColorSpaceRef)_finchUntaggedSpace { return _space; }
- (void)_finchDrawContent:(CGContextRef)cg
{
    if (!_drawing)
        return;
    CGImageRef image = FinchSurfaceCreateImage(_drawing, NO, NULL);
    CGRect whole = self.bounds;
    CGContextSaveGState(cg);
    if (FinchHostFlipped) /* (upright, as it was drawn to be there) */
        CGContextConcatCTM(cg, CGAffineTransformMake(1, 0, 0, -1, 0, CGRectGetMinY(whole) + CGRectGetMaxY(whole)));
    CGContextDrawImage(cg, whole, image);
    CGContextRestoreGState(cg);
    CGImageRelease(image);
}
@end

/* A replicator whose copies are each as they were at their time. */
@interface FinchRemoteReplicator : CAReplicatorLayer
@end
@implementation FinchRemoteReplicator
- (void)dealloc
{
    [self _finchSetCopies:nil];
    [super dealloc];
}
@end

/* (the description is another process's, which need not mean well: nothing in it is taken on trust) */
typedef struct {
    const uint8_t *at, *end;
    BOOL bad;
    NSArray *surfaces;
    uint32_t context;
    CGColorSpaceRef space;
    int layers;
    NSMutableArray *hosts;
} Reader;

static BOOL
get(Reader *r, void *p, size_t n)
{
    if (r->bad || (size_t)(r->end - r->at) < n) {
        r->bad = YES;
        memset(p, 0, n);
        return NO;
    }
    memcpy(p, r->at, n);
    r->at += n;
    return YES;
}

static uint32_t get_word(Reader *r) { uint32_t v; get(r, &v, sizeof v); return v; }

/* (numbers that aren't would go far into the drawing) */
static BOOL
get_numbers(Reader *r, double *v, size_t n)
{
    get(r, v, n * sizeof *v);
    for (size_t i = 0; i < n; i++)
        if (!isfinite(v[i])) {
            r->bad = YES;
            v[i] = 0;
        }
    return !r->bad;
}
static double get_number(Reader *r) { double v; get_numbers(r, &v, 1); return v; }
#define GET_NUMBERS(r, v) get_numbers(r, (double *)(void *)&(v), sizeof(v) / (sizeof(double)))

static CGColorRef
get_color(Reader *r)
{
    static CGColorSpaceRef srgb;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ srgb = CGColorSpaceCreateWithName(kCGColorSpaceExtendedSRGB); });
    CGFloat v[4];
    GET_NUMBERS(r, v);
    return (CGColorRef)[(id)CGColorCreate(srgb, v) autorelease];
}

/* A count of things that take so many bytes each at least. */
static uint32_t
get_count(Reader *r, size_t each)
{
    uint32_t n = get_word(r);
    if (n > (size_t)(r->end - r->at) / each) {
        r->bad = YES;
        return 0;
    }
    return n;
}

static NSString *
get_string(Reader *r)
{
    uint32_t n = get_count(r, 1);
    NSString *s = [[[NSString alloc] initWithBytes:r->at length:n encoding:NSUTF8StringEncoding] autorelease];
    r->at += n;
    return s ?: @"";
}

static id
get_surface(Reader *r)
{
    uint32_t i = get_word(r);
    if (i >= [r->surfaces count]) {
        r->bad = YES;
        return nil;
    }
    id s = r->surfaces[i];
    return s == [NSNull null] ? nil : s;
}

static CGPathRef
get_path(Reader *r)
{
    CGMutablePathRef path = CGPathCreateMutable();
    for (uint32_t n = get_count(r, sizeof(uint32_t)); n && !r->bad; n--) {
        static const int points[] = {1, 1, 2, 3, 0};
        uint32_t type = get_word(r);
        CGPoint p[3] = {{0, 0}};
        if (type > kCGPathElementCloseSubpath || !get_numbers(r, &p[0].x, (size_t)points[type] * 2) ||
            (type != kCGPathElementMoveToPoint && CGPathIsEmpty(path))) {
            r->bad = YES;
            break;
        }
        switch (type) {
        case kCGPathElementMoveToPoint: CGPathMoveToPoint(path, NULL, p[0].x, p[0].y); break;
        case kCGPathElementAddLineToPoint: CGPathAddLineToPoint(path, NULL, p[0].x, p[0].y); break;
        case kCGPathElementAddQuadCurveToPoint: CGPathAddQuadCurveToPoint(path, NULL, p[0].x, p[0].y, p[1].x, p[1].y); break;
        case kCGPathElementAddCurveToPoint: CGPathAddCurveToPoint(path, NULL, p[0].x, p[0].y, p[1].x, p[1].y, p[2].x, p[2].y); break;
        default: CGPathCloseSubpath(path);
        }
    }
    return (CGPathRef)[(id)path autorelease];
}

static CALayer *layer_from(Reader *r, int depth);

static NSArray *
get_sublayers(Reader *r, int depth)
{
    NSMutableArray *all = [NSMutableArray array];
    for (uint32_t n = get_count(r, sizeof(uint32_t)); n && !r->bad; n--) {
        CALayer *s = layer_from(r, depth + 1);
        if (s) [all addObject:s];
    }
    return all;
}

static CALayer *
layer_from(Reader *r, int depth)
{
    uint32_t fields = get_word(r);
    if (r->bad || depth > kDeepest + 1 || ++r->layers > kMostLayers) {
        r->bad = YES;
        return nil;
    }
    /* what kind comes last, but the layer first */
    CGRect bounds = CGRectZero, part = CGRectMake(0, 0, 1, 1);
    CGPoint position = CGPointZero, anchor = CGPointMake(0.5, 0.5);
    CATransform3D transform = CATransform3DIdentity, sublayer = CATransform3DIdentity;
    double z = 0, anchorZ = 0, amount = 0, opacity = 1, border = 0, radius = 0, scale = 1, fade = 1, shadow[4] = {0};
    CGColorRef background = NULL, borderColor = NULL, shadowColor = NULL, multiply = NULL;
    uint32_t corners = 15;
    id contents = nil, old = nil, drawn = nil;
    NSString *gravity = nil, *swizzle = nil;
    CALayer *mask = nil, *before = nil;
    CATransition *transition = nil;
    NSArray *sublayers = nil;
    if (fields & kBounds) GET_NUMBERS(r, bounds);
    if (fields & kPosition) GET_NUMBERS(r, position);
    if (fields & kAnchor) GET_NUMBERS(r, anchor);
    if (fields & kZPosition) z = get_number(r);
    if (fields & kTransform) GET_NUMBERS(r, transform);
    if (fields & kSublayerTransform) GET_NUMBERS(r, sublayer);
    if (fields & kOpacity) opacity = get_number(r);
    if (fields & kBackground) background = get_color(r);
    if (fields & kBorder) border = get_number(r), borderColor = get_color(r);
    if (fields & kCorners) radius = get_number(r), corners = get_word(r);
    if (fields & kShadow) GET_NUMBERS(r, shadow), shadowColor = get_color(r);
    if (fields & kContents) contents = get_surface(r);
    if (fields & kContentsRect) GET_NUMBERS(r, part);
    if (fields & kGravity) gravity = get_string(r);
    if (fields & kContentsScale) scale = get_number(r);
    if (fields & kFade) old = get_surface(r), fade = get_number(r);
    if (fields & kSwizzle) swizzle = get_string(r);
    if (fields & kMultiply) multiply = get_color(r);
    if (fields & kDrawn) drawn = get_surface(r);
    if (fields & kMask) {
        mask = get_word(r) ? layer_from(r, depth + 1) : [CALayer layer];
    }
    if (fields & kSublayers) sublayers = get_sublayers(r, depth);
    if (fields & kAnchorZ) anchorZ = get_number(r);
    if (fields & kTransition) {
        transition = [CATransition animation];
        transition.type = get_string(r), transition.subtype = get_string(r);
        amount = MAX(0, MIN(1, get_number(r)));
        before = get_word(r) ? layer_from(r, depth + 1) : nil;
    }

    CALayer *l;
    uint32_t kind = fields & kKind ? get_word(r) : 0;
    if (kind == kHost) {
        CALayerHost *h = [CALayerHost layer];
        h.contextId = get_word(r);
        h.preservesFlip = get_word(r) != 0;
        [h _finchSetWithin:r->context];
        [r->hosts addObject:h];
        l = h;
    } else if (kind == kShape) {
        CAShapeLayer *s = [CAShapeLayer layer];
        s.path = get_path(r);
        uint32_t has = get_word(r);
        CGColorRef fill = get_color(r), stroke = get_color(r);
        s.fillColor = has & 1 ? fill : NULL;
        s.strokeColor = has & 2 ? stroke : NULL;
        s.fillRule = get_string(r);
        s.lineCap = get_string(r);
        s.lineJoin = get_string(r);
        s.lineWidth = get_number(r);
        s.miterLimit = get_number(r);
        s.strokeStart = get_number(r);
        s.strokeEnd = get_number(r);
        s.lineDashPhase = get_number(r);
        NSMutableArray *dashes = [NSMutableArray array];
        for (uint32_t n = get_count(r, sizeof(double)); n && n <= 64; n--) [dashes addObject:@(MAX(0, get_number(r)))];
        s.lineDashPattern = [dashes count] ? dashes : nil;
        l = s;
    } else if (kind == kGradient) {
        CAGradientLayer *g = [CAGradientLayer layer];
        CGPoint ends[2];
        GET_NUMBERS(r, ends);
        g.startPoint = ends[0], g.endPoint = ends[1];
        g.type = get_string(r);
        NSMutableArray *colors = [NSMutableArray array], *locations = [NSMutableArray array];
        for (uint32_t n = MIN(get_count(r, 4 * sizeof(double)), 4096); n; n--) [colors addObject:(id)get_color(r)];
        g.colors = colors;
        for (uint32_t n = MIN(get_count(r, sizeof(double)), 4096); n; n--) [locations addObject:@(get_number(r))];
        g.locations = [locations count] ? locations : nil;
        l = g;
    } else if (kind == kReplicator || kind == kCopies) {
        CAReplicatorLayer *c = kind == kCopies ? [FinchRemoteReplicator layer] : [CAReplicatorLayer layer];
        CATransform3D step;
        double more[4];
        uint32_t copies = MIN(get_word(r), 10000);
        c.instanceCount = copies;
        GET_NUMBERS(r, step);
        c.instanceTransform = step;
        c.instanceColor = get_color(r);
        GET_NUMBERS(r, more);
        c.instanceRedOffset = (float)more[0], c.instanceGreenOffset = (float)more[1], c.instanceBlueOffset = (float)more[2];
        c.instanceAlphaOffset = (float)more[3];
        c.preservesDepth = get_word(r) != 0;
        if (kind == kCopies) {
            NSMutableArray *all = [NSMutableArray array];
            for (uint32_t i = 1; i < copies && !r->bad; i++) [all addObject:get_sublayers(r, depth)];
            [c _finchSetCopies:all];
        }
        l = c;
    } else if (kind == kSpace) {
        l = [CATransformLayer layer];
    } else {
        FinchRemoteLayer *f = [FinchRemoteLayer layer];
        f->_drawing = (IOSurfaceRef)[drawn retain];
        f->_space = CGColorSpaceRetain(r->space);
        l = f;
        if (kind)
            r->bad = YES;
    }
    if (r->bad)
        return nil;
    l.bounds = bounds;
    l.position = position;
    l.anchorPoint = anchor;
    l.anchorPointZ = anchorZ;
    l.zPosition = z;
    l.transform = transform;
    l.sublayerTransform = sublayer;
    l.opacity = (float)opacity;
    l.backgroundColor = background;
    l.borderWidth = border;
    if (borderColor) l.borderColor = borderColor;
    l.cornerRadius = radius;
    l.maskedCorners = corners;
    if (shadowColor) {
        l.shadowOpacity = (float)shadow[0], l.shadowRadius = shadow[1], l.shadowOffset = CGSizeMake(shadow[2], shadow[3]);
        l.shadowColor = shadowColor;
    }
    l.contents = contents;
    l.contentsRect = part;
    if (gravity) l.contentsGravity = gravity;
    l.contentsScale = scale;
    if (old) [l _finchCrossfadeFrom:old amount:fade];
    if (swizzle) [l setContentsSwizzle:swizzle];
    if (multiply) [l setContentsMultiplyColor:multiply];
    l.hidden = (fields & kHidden) != 0;
    l.masksToBounds = (fields & kMasks) != 0;
    l.geometryFlipped = (fields & kFlipped) != 0;
    l.opaque = (fields & kOpaque) != 0;
    l.doubleSided = !(fields & kOneSided);
    if (fields & kNearest) l.magnificationFilter = kCAFilterNearest;
    if (mask) l.mask = mask;
    if (transition) [l _finchTransition:transition from:before amount:amount];
    for (CALayer *s in sublayers) [l addSublayer:s];
    return l;
}

/* A commit as layers, or nil if it isn't one. */
static FinchTree *
decode_tree(NSData *data, NSArray *surfaces, uint32_t contextId)
{
    Reader r = {[data bytes], (const uint8_t *)[data bytes] + [data length], NO, surfaces, contextId, NULL, 0, [NSMutableArray array]};
    uint32_t n = get_count(&r, 1);
    if (n) {
        NSData *profile = [NSData dataWithBytes:r.at length:n];
        r.at += n;
        r.space = CGColorSpaceCreateWithICCData((CFDataRef)profile);
        if (r.space && CGColorSpaceGetModel(r.space) != kCGColorSpaceModelRGB) {
            CGColorSpaceRelease(r.space);
            r.space = NULL;
        }
    }
    FinchTree *t = [[[FinchTree alloc] init] autorelease];
    FinchLayersUnwatched = YES;
    if (get_word(&r)) /* (0: the context has no layer) */
        t->root = [layer_from(&r, 0) retain];
    FinchLayersUnwatched = NO;
    CGColorSpaceRelease(r.space);
    NSMutableArray *used = [[NSMutableArray alloc] init];
    for (id s in surfaces)
        if (s != [NSNull null]) {
            IOSurfaceIncrementUseCount((IOSurfaceRef)s);
            [used addObject:s];
        }
    t->surfaces = used;
    t->hosts = [r.hosts copy];
    return r.bad ? nil : t;
}

#pragma mark - Showing contexts

/* Has every layer that shows a context drawn again: its hosts, or the hosts of the context they are in. */
static void
redraw(FinchHosted *h)
{
    if (!h || h->telling || !h->hosts)
        return;
    h->telling = YES;
    CFIndex n = CFSetGetCount(h->hosts);
    const void **all = malloc((size_t)n * sizeof *all + 1);
    CFSetGetValues(h->hosts, all);
    for (CFIndex i = 0; i < n; i++) {
        CALayerHost *host = (CALayerHost *)all[i];
        uint32_t within = [host _finchWithin];
        if (within)
            redraw(hosted[@(within)]);
        else
            [host _finchChanged];
    }
    free(all);
    h->telling = NO;
}

/* What a context shows from now on (nil: nothing). */
static void
show_tree(uint32_t contextId, FinchTree *tree)
{
    if (!pthread_main_np()) {
        dispatch_async(dispatch_get_main_queue(), ^{ show_tree(contextId, tree); });
        return;
    }
    FinchLayerLock();
    FinchHosted *h = [[hosted[@(contextId)] retain] autorelease];
    FinchTree *old = nil;
    if (h) {
        old = h->tree;
        h->tree = [tree retain];
        /* (contexts in the context go on showing, though its layers for them are new) */
        for (CALayerHost *inner in tree ? tree->hosts : nil)
            if (hosted[@(inner.contextId)])
                [inner _finchJoin];
        redraw(h);
    }
    FinchLayerUnlock();
    [old release];
}

/* The contexts this thread is drawing, one in another: none is drawn within itself. */
typedef struct Drawing {
    uint32_t contextId;
    struct Drawing *outer;
} Drawing;
static _Thread_local Drawing *drawing;

@implementation CALayerHost {
@public
    uint32_t _contextId, _within;
    BOOL _showing, _inheritsSecurity, _preservesFlip;   /* _showing: in the table */
}

- (instancetype)initWithLayer:(id)layer
{
    self = [super initWithLayer:layer];
    _showing = NO;   /* (that's the model's) */
    return self;
}

- (BOOL)_finchDrawsOutside { return YES; }
/* (what it shows, either way up) */
- (CGRect)_finchExtent
{
    CGRect b = self.bounds;
    for (Drawing *d = drawing; d; d = d->outer)
        if (d->contextId == _contextId)
            return b;
    FinchTree *tree = [self _finchCopyTree];
    if (tree && tree->root) {
        Drawing here = {_contextId, drawing};
        drawing = &here;
        CGRect r = FinchLayerExtentUnder(tree->root, self);
        drawing = here.outer;
        CGRect turned = CGRectMake(r.origin.x, CGRectGetMinY(b) + CGRectGetMaxY(b) - CGRectGetMaxY(r), r.size.width, r.size.height);
        b = CGRectUnion(b, CGRectUnion(r, turned));
    }
    [tree release];
    return b;
}
- (uint32_t)contextId { return _contextId; }
- (BOOL)inheritsSecurity { return _inheritsSecurity; }
- (void)setInheritsSecurity:(BOOL)f { _inheritsSecurity = f; }
- (BOOL)preservesFlip { return _preservesFlip; }
- (void)setPreservesFlip:(BOOL)f
{
    _preservesFlip = f;
    [self _finchChanged];
}
- (void)_finchSetWithin:(uint32_t)contextId { _within = contextId; }
- (uint32_t)_finchWithin { return _within; }

- (void)_finchForgetContext
{
    FinchHosted *gone = nil;
    FinchLayerLock();
    if (_showing) {
        _showing = NO;
        FinchHosted *h = hosted[@(_contextId)];
        CFSetRemoveValue(h->hosts, self);
        if (!CFSetGetCount(h->hosts)) {
            if (h->subscribed)
                tell_broker(FRS_UNSUBSCRIBE, _contextId);
            gone = [h retain];
            [hosted removeObjectForKey:@(_contextId)];
        }
    }
    FinchLayerUnlock();
    [gone release]; /* (now: its surfaces are somebody's to draw in) */
}

- (void)setContextId:(uint32_t)contextId
{
    if (contextId == _contextId)
        return;
    [self _finchForgetContext];
    _contextId = contextId;
    [self _finchChanged];
}

- (void)dealloc
{
    [self _finchForgetContext];
    [super dealloc];
}

/* One of the hosts told of the context's changes. */
- (void)_finchJoin
{
    FinchHosted *h = hosted[@(_contextId)];
    if (!h || _showing)
        return;
    _showing = YES;
    CFSetAddValue(h->hosts, self);
}

/* The context's tree as it is now. The first time the host draws, it asks for it. */
- (FinchTree *)_finchCopyTree
{
    if (!_contextId)
        return nil;
    FinchLayerLock();
    CALayerHost *model = (CALayerHost *)[self modelLayer];
    FinchHosted *h = hosted[@(_contextId)];
    if (!h && model->_contextId == _contextId) {
        if (!hosted)
            hosted = [[NSMutableDictionary alloc] init];
        h = [[FinchHosted alloc] init];
        h->contextId = _contextId;
        h->hosts = CFSetCreateMutable(NULL, 0, NULL);
        hosted[@(_contextId)] = h;
        [h release];
        CAContext *own = context_with_id(_contextId);
        if (own) {
            h->tree = [[own _finchLastTree] retain];
        } else if (the_broker()) {
            h->subscribed = YES;
            tell_broker(FRS_SUBSCRIBE, _contextId);
        }
    }
    if (h && model->_contextId == _contextId)
        [model _finchJoin];
    FinchTree *t = h ? [h->tree retain] : nil;
    FinchLayerUnlock();
    return t;
}

- (void)_finchDrawContent:(CGContextRef)cg
{
    for (Drawing *d = drawing; d; d = d->outer)
        if (d->contextId == _contextId)
            return;
    FinchTree *tree = [self _finchCopyTree];
    if (tree && tree->root) {
        Drawing here = {_contextId, drawing};
        drawing = &here;
        BOOL mirrored = FinchDrawnMirrored, above = FinchHostFlipped, flipped = [self contentsAreFlipped];
        CGContextSaveGState(cg);
        /* the context has y up here, whatever the layers around the host have, unless it's told to keep theirs */
        if (_preservesFlip) {
            FinchHostFlipped = flipped;
        } else if (mirrored != flipped) {
            CGRect b = self.bounds;
            CGContextConcatCTM(cg, CGAffineTransformMake(1, 0, 0, -1, 0, CGRectGetMinY(b) + CGRectGetMaxY(b)));
        }
        if (!_preservesFlip)
            FinchHostFlipped = FinchDrawnMirrored = NO;
        FinchLayerDrawUnder(tree->root, self, cg);
        FinchDrawnMirrored = mirrored;
        FinchHostFlipped = above;
        CGContextRestoreGState(cg);
        drawing = here.outer;
    }
    [tree release];
}

@end

#pragma mark - Contexts

@implementation CAContext {
@public
    uint32_t _id;
    CALayer *_layer;
    NSDictionary *_options;
    BOOL _remote, _hostedElsewhere, _dirty, _sending, _invalid;
    CFMutableSetRef _open;                  /* threads with a transaction open that has changed the tree */
    uint64_t _sequence;
    NSMutableDictionary<NSNumber *, NSArray *> *_shown;   /* the surfaces of commits that show, by sequence */
    NSMutableDictionary *_made, *_using;    /* surfaces made for contents and drawings: the last commit's, this one's */
    NSData *_last;                          /* the last commit */
    mach_port_t _fence;
    CGColorSpaceRef _colorSpace;
    BOOL _secure;
    float _level;
}
@synthesize secure = _secure, level = _level;

+ (instancetype)_finchContextWithOptions:(NSDictionary *)options remote:(BOOL)remote
{
    CAContext *c = [[[self alloc] init] autorelease];
    if (!c)
        return nil;
    c->_options = [options copy] ?: [[NSDictionary alloc] init];
    c->_open = CFSetCreateMutable(NULL, 0, NULL);
    c->_shown = [[NSMutableDictionary alloc] init];
    c->_colorSpace = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    if (remote && the_broker()) {
        FRSMessage m;
        FRSReceived r;
        FRSPrepare(&m, FRS_CREATE_CONTEXT);
        if (FRSCall(&m, broker, &r)) {
            c->_id = r.m.context;
            c->_remote = c->_id != 0;
            mach_msg_destroy(&r.m.head);
        }
    }
    FinchLayerLock();
    if (!contexts_by_id) {
        contexts_by_id = CFDictionaryCreateMutable(NULL, 0, NULL, NULL);
        contexts_by_root = CFDictionaryCreateMutable(NULL, 0, NULL, NULL);
    }
    /* (without a broker, one that only this process can show) */
    while (!c->_id || (!c->_remote && context_with_id(c->_id)))
        c->_id = arc4random();
    CFDictionarySetValue(contexts_by_id, (void *)(uintptr_t)c->_id, c);
    FinchLayerUnlock();
    return c;
}

BOOL
FinchContextsExist(void)
{
    FinchLayerLock();
    BOOL any = contexts_by_root && CFDictionaryGetCount(contexts_by_root);
    FinchLayerUnlock();
    return any;
}

+ (instancetype)localContext { return [self _finchContextWithOptions:nil remote:NO]; }
+ (instancetype)localContextWithOptions:(NSDictionary *)options { return [self _finchContextWithOptions:options remote:NO]; }
+ (instancetype)remoteContext { return [self _finchContextWithOptions:nil remote:YES]; }
+ (instancetype)remoteContextWithOptions:(NSDictionary *)options { return [self _finchContextWithOptions:options remote:YES]; }
/* A process whose sandbox keeps it from the window server (WebKit's) says so: then there are no contexts of a connection,
   only remote ones, which need none here. */
static BOOL no_connections;
+ (void)setAllowsCGSConnections:(BOOL)flag { no_connections = !flag; }

/* (a process has one connection to the window server, and the context is the process's) */
+ (instancetype)contextWithCGSConnection:(int)cid options:(NSDictionary *)options { return no_connections ? nil : [self _finchContextWithOptions:options remote:YES]; }

+ (NSArray<CAContext *> *)allContexts
{
    FinchLayerLock();
    CFIndex n = contexts_by_id ? CFDictionaryGetCount(contexts_by_id) : 0;
    const void **all = malloc((size_t)n * sizeof *all + 1);
    if (n) CFDictionaryGetKeysAndValues(contexts_by_id, NULL, all);
    NSMutableArray *a = [NSMutableArray array];
    for (CFIndex i = 0; i < n; i++) {
        CAContext *c = context_kept((CAContext *)all[i]);
        if (c) [a addObject:c];
    }
    free(all);
    FinchLayerUnlock();
    return a;
}

+ (CAContext *)contextWithId:(uint32_t)contextId
{
    FinchLayerLock();
    CAContext *c = context_kept(context_with_id(contextId));
    FinchLayerUnlock();
    return c;
}

- (uint32_t)contextId { return _id; }
- (BOOL)valid { return YES; }   /* (one that was invalidated says so too, as Core Animation's) */
- (NSDictionary *)options { return _options; }
- (CALayer *)layer { return [[_layer retain] autorelease]; }

static void
context_needs_commit(void)
{
    FinchCommitWhenIdle();
    if (pthread_main_np()) FinchEnsureTransaction();
    else CFRunLoopWakeUp(CFRunLoopGetMain());
}

/* The tree changed: it's sent when the transactions that change it are over. */
- (void)_finchTouch
{
    FinchLayerLock();
    if (!_sending && !_invalid) {
        _dirty = YES;
        /* (the main thread's implicit transaction lasts until its run loop's turn is over) */
        if (FinchExplicitTransactionOpen() || pthread_main_np())
            CFSetAddValue(_open, pthread_self());
    }
    FinchLayerUnlock();
    context_needs_commit();
}

- (void)setLayer:(CALayer *)layer
{
    FinchLayerLock();
    if (layer != _layer && !_invalid) {
        CALayer *old = _layer;
        _layer = [layer retain];
        if (old && CFDictionaryGetValue(contexts_by_root, old) == self)
            CFDictionaryRemoveValue(contexts_by_root, old);
        if (layer) {
            CFDictionarySetValue(contexts_by_root, layer, self);
            FinchLayerNeedsCommit(layer);
        }
        if (old)
            FinchLayerNeedsCommit(old);
        [old autorelease];
    }
    FinchLayerUnlock();
    [self _finchTouch];
}

- (CGColorSpaceRef)colorSpace { return _colorSpace; }
/* (what surfaces that name no colour space are in) */
- (void)setColorSpace:(CGColorSpaceRef)space
{
    CGColorSpaceRetain(space);
    CGColorSpaceRelease(_colorSpace);
    _colorSpace = space;
    [self _finchTouch];
}

- (void)invalidate
{
    FinchLayerLock();
    BOOL was = _invalid;
    if (!was) {
        [self setLayer:nil];
        _invalid = YES;
        _dirty = NO;
        if (_remote)
            tell_broker(FRS_DESTROY_CONTEXT, _id);
        if (contexts_by_id)
            CFDictionaryRemoveValue(contexts_by_id, (void *)(uintptr_t)_id);
        /* (nobody is left to say that they aren't shown: hosts have their own use counts) */
        for (NSNumber *n in [_shown allKeys])
            context_forget(self, n);
    }
    FinchLayerUnlock();
    if (!was)
        show_tree(_id, nil);
}

- (void)dealloc
{
    [self invalidate];
    if (_fence) mach_port_deallocate(mach_task_self(), _fence);
    [_options release];
    if (_open) CFRelease(_open);
    [_shown release];
    [_made release];
    [_using release];
    [_last release];
    CGColorSpaceRelease(_colorSpace);
    [super dealloc];
}

/* A commit nobody shows any more: its surfaces are the app's again. */
static void
context_forget(CAContext *c, NSNumber *sequence)
{
    NSArray *surfaces = c->_shown[sequence];
    for (id s in surfaces)
        IOSurfaceDecrementUseCount((IOSurfaceRef)s);
    [c->_shown removeObjectForKey:sequence];
}

static void
context_released(uint32_t contextId, uint64_t sequence)
{
    FinchLayerLock();
    CAContext *c = context_with_id(contextId);
    if (c)
        context_forget(c, @(sequence));
    FinchLayerUnlock();
}

static void
context_hosted(uint32_t contextId, BOOL flag)
{
    FinchLayerLock();
    CAContext *c = context_with_id(contextId);
    if (c) {
        BOOL behind = flag && !c->_hostedElsewhere && c->_layer && FinchIsPlaying(c->_layer);
        c->_hostedElsewhere = flag;
        if (behind) { /* its animations went on unseen */
            c->_dirty = YES;
            context_needs_commit();
        }
    }
    FinchLayerUnlock();
}

#pragma mark Committing

- (IOSurfaceRef)_finchSurfaceForKey:(id)key make:(IOSurfaceRef (^)(void))make
{
    id s = _using[key] ?: _made[key];
    if (!s)
        s = [(id)make() autorelease];
    if (s)
        _using[key] = s;
    return (IOSurfaceRef)s;
}

- (void)_finchSend
{
    _sending = YES;
    _dirty = NO;
    @autoreleasepool {
        Writer w = {[NSMutableData dataWithCapacity:4096], [NSMutableArray array], self, CACurrentMediaTime()};
        NSData *profile = nil;
        CFStringRef name = _colorSpace ? CGColorSpaceCopyName(_colorSpace) : NULL;
        if (_colorSpace && !(name && CFEqual(name, kCGColorSpaceSRGB)))
            profile = [(id)CGColorSpaceCopyICCData(_colorSpace) autorelease];
        if (name) CFRelease(name);
        put_word(&w, (uint32_t)[profile length]);
        put(&w, [profile bytes], [profile length]);
        put_word(&w, _layer != nil);
        _using = [[NSMutableDictionary alloc] init];
        if (_layer)
            describe(&w, _layer, 0);
        [_made release];
        _made = _using;
        _using = nil;

        uint64_t before = _sequence++;
        for (id s in w.surfaces)
            IOSurfaceIncrementUseCount((IOSurfaceRef)s);
        _shown[@(_sequence)] = w.surfaces;
        [_last release];
        _last = [w.data retain];
        BOOL sent = NO;
        if (_remote) {
            FRSMessage m;
            FRSPrepare(&m, FRS_COMMIT);
            NSUInteger n = [w.surfaces count];
            mach_port_t *ports = malloc(n * sizeof *ports + 1);
            for (NSUInteger i = 0; i < n; i++)
                ports[i] = IOSurfaceCreateMachPort((IOSurfaceRef)w.surfaces[i]);
            m.context = _id;
            m.sequence = _sequence;
            m.port.name = _fence;
            m.data.address = (void *)[w.data bytes];
            m.data.size = (mach_msg_size_t)[w.data length];
            sent = FRSSendSurfaces(&m, broker, ports, (uint32_t)n, 1000) == KERN_SUCCESS;
            for (NSUInteger i = 0; i < n; i++)
                mach_port_deallocate(mach_task_self(), ports[i]);
            free(ports);
        }
        if (_fence) {
            mach_port_deallocate(mach_task_self(), _fence);
            _fence = MACH_PORT_NULL;
        }
        FinchHosted *h = hosted[@(_id)];
        if (h && !h->subscribed)
            show_tree(_id, [self _finchLastTree]);
        /* (without the broker nobody else has the one before) */
        if (!sent && before)
            for (NSNumber *n in [_shown allKeys])
                if ([n unsignedLongLongValue] <= before) context_forget(self, n);
    }
    _sending = NO;
}

/* The last commit as this process shows it. */
- (FinchTree *)_finchLastTree
{
    return _last ? decode_tree(_last, _shown[@(_sequence)] ?: @[], _id) : nil;
}

#pragma mark Fences

/* A right that commits of several contexts, in any processes, can carry: they show together,
   once every holder has committed with it or let go of it. */
- (mach_port_t)createFencePort
{
    FRSMessage m;
    FRSReceived r;
    FRSPrepare(&m, FRS_CREATE_FENCE);
    m.context = _id;
    return _remote && !_invalid && FRSCall(&m, broker, &r) ? r.m.port.name : MACH_PORT_NULL;
}

- (void)setFencePort:(mach_port_t)port { [self setFencePort:port commitHandler:nil]; }

- (void)setFencePort:(mach_port_t)port commitHandler:(void (^)(void))handler
{
    extern void FinchAddCommitHandler(void (^block)(void), int phase);
    FinchLayerLock();
    if (_fence)
        mach_port_deallocate(mach_task_self(), _fence);
    _fence = MACH_PORT_VALID(port) && mach_port_mod_refs(mach_task_self(), port, MACH_PORT_RIGHT_SEND, 1) == KERN_SUCCESS ? port : MACH_PORT_NULL;
    FinchLayerUnlock();
    if (handler)
        FinchAddCommitHandler(handler, 1);
    [self _finchTouch];
}

- (void)invalidateFences
{
    if (_remote)
        tell_broker(FRS_INVALIDATE_FENCES, _id);
}

@end

@implementation CALayer (FinchContext)
/* The context whose tree the layer is in. (A window's own layers are in none.) */
- (CAContext *)context
{
    CALayer *root = [self modelLayer];
    for (CALayer *up; (up = [root _finchParent]);) root = up;
    FinchLayerLock();
    CAContext *c = contexts_by_root ? context_kept((CAContext *)CFDictionaryGetValue(contexts_by_root, root)) : nil;
    FinchLayerUnlock();
    return c;
}
- (CGColorSpaceRef)_finchUntaggedSpace { return NULL; }
/* The same surface with something else drawn in it. */
- (void)setContentsChanged { [self _finchChanged]; }
@end

#pragma mark - For CALayer and the clock

BOOL
FinchContextHasRoot(CALayer *root)
{
    if (!contexts_by_root)
        return NO;
    FinchLayerLock();
    BOOL yes = CFDictionaryContainsKey(contexts_by_root, root);
    FinchLayerUnlock();
    return yes;
}

void
FinchContextLayerChanged(CALayer *layer)
{
    if (!contexts_by_root || !CFDictionaryGetCount(contexts_by_root) || [layer modelLayer] != layer)
        return;
    CALayer *root = layer;
    for (CALayer *up; (up = [root _finchParent]);) root = up;
    FinchLayerLock();
    CAContext *c = (CAContext *)CFDictionaryGetValue(contexts_by_root, root);
    if (c && !c->_sending) {
        [c _finchTouch];
    }
    FinchLayerUnlock();
}

BOOL
FinchContextIsUnhosted(CALayer *layer)
{
    CAContext *c = [layer context];
    if (!c)
        return NO;
    FinchLayerLock();
    BOOL yes = !c->_hostedElsewhere && !hosted[@(c->_id)];
    FinchLayerUnlock();
    return yes;
}

/* The contexts to send at the end of this thread's transaction: those that changed, but for one that
   another thread is still in the middle of changing too, which sends it all when it's done. */
static void
each_changed(void (^with)(CAContext *c))
{
    if (!contexts_by_id)
        return;
    FinchLayerLock();
    CFIndex n = CFDictionaryGetCount(contexts_by_id);
    const void **ids = malloc((size_t)n * sizeof *ids + 1);
    CFDictionaryGetKeysAndValues(contexts_by_id, ids, NULL);
    for (CFIndex i = 0; i < n; i++) {
        CAContext *c = context_with_id((uint32_t)(uintptr_t)ids[i]);
        if (!c) /* (gone meanwhile) */
            continue;
        CFSetRemoveValue(c->_open, pthread_self());
        if (c->_dirty && !c->_sending && !CFSetGetCount(c->_open))
            with(c);
    }
    free(ids);
    FinchLayerUnlock();
}

static void
display_tree(CALayer *l)
{
    [l displayIfNeeded];
    for (CALayer *s in l.sublayers)
        display_tree(s);
    if (l.mask)
        display_tree(l.mask);
}

/* Before a commit: the trees it sends are laid out and what they draw is drawn. */
void
FinchContextsPrepare(void)
{
    each_changed(^(CAContext *c) {
        if (!c->_layer)
            return;
        BOOL was = [CATransaction disableActions];
        [CATransaction setDisableActions:YES];
        [c->_layer layoutIfNeeded];
        display_tree(c->_layer);
        [CATransaction setDisableActions:was];
    });
}

BOOL
FinchContextsCommit(void)
{
    each_changed(^(CAContext *c) { [c _finchSend]; });
    return contexts_by_id && CFDictionaryGetCount(contexts_by_id);
}
