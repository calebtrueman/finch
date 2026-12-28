/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-layerhost-window-test: CAContext and CALayerHost between processes, on the screen of a
 * headless Finch window server. The test starts copies of itself that make layer trees in
 * contexts, as a browser's GPU process does, and shows them in its own window; what the
 * server's picture of the screen shows is checked. Finch-only: compare with
 * layerhost-window-test.expected.
 *
 *   finch-layerhost-window-test [path to finch-windowserver]
 *   finch-layerhost-window-test --rate [path]     frames a second, on stdout
 */
#import <AppKit/AppKit.h>
#import <AVFoundation/AVFoundation.h>
#import <IOSurface/IOSurfaceObjC.h>
#import <QuartzCore/QuartzCore.h>
#include "../WindowServer/FinchRSProtocol.h"
#include <dlfcn.h>
#include <fcntl.h>
#include <sandbox.h>
#include <signal.h>
#include <spawn.h>
#include <sys/resource.h>
#include <sys/wait.h>

extern char **environ;
bool FWSConnect(void);
CGImageRef FWSCopyScreenImage(void);
extern int sandbox_init_with_parameters(const char *profile, uint64_t flags, const char *const parameters[], char **error);

@interface CAContext : NSObject
+ (instancetype)localContext;
+ (instancetype)contextWithCGSConnection:(int)cid options:(NSDictionary *)options;
@property (retain) CALayer *layer;
@property (readonly) uint32_t contextId;
- (void)invalidate;
- (mach_port_t)createFencePort;
- (void)setFencePort:(mach_port_t)port;
- (void)setFencePort:(mach_port_t)port commitHandler:(void (^)(void))handler;
- (void)invalidateFences;
@end
@interface CALayerHost : CALayer
@property uint32_t contextId;
@property BOOL preservesFlip;
@end
@interface CALayer (Context)
- (CAContext *)context;
@end
extern int CGSMainConnectionID(void);

/* --- layer trees, the same in either process --- */

static CGColorRef
rgb(double r, double g, double b, double a)
{
    return (__bridge CGColorRef)CFBridgingRelease(CGColorCreateSRGB(r, g, b, a));
}

static IOSurfaceRef
surface(int w, int h, NSDictionary *more)
{
    NSMutableDictionary *d = [@{(id)kIOSurfaceWidth : @(w), (id)kIOSurfaceHeight : @(h), (id)kIOSurfaceBytesPerElement : @4,
                                (id)kIOSurfacePixelFormat : @((uint32_t)'BGRA')} mutableCopy];
    [d addEntriesFromDictionary:more];
    return IOSurfaceCreate((__bridge CFDictionaryRef)d);
}

static void
fill(IOSurfaceRef s, uint32_t argb)
{
    IOSurfaceLock(s, 0, NULL);
    uint32_t *p = IOSurfaceGetBaseAddress(s);
    size_t n = IOSurfaceGetBytesPerRow(s) / 4;
    for (size_t y = 0; y < IOSurfaceGetHeight(s); y++)
        for (size_t x = 0; x < IOSurfaceGetWidth(s); x++) p[y * n + x] = argb;
    IOSurfaceUnlock(s, 0, NULL);
}

/* red, green over blue, yellow */
static IOSurfaceRef
quarters(int w, int h)
{
    IOSurfaceRef s = surface(w, h, nil);
    uint32_t *p = IOSurfaceGetBaseAddress(s);
    size_t n = IOSurfaceGetBytesPerRow(s) / 4;
    static const uint32_t c[] = {0xffff0000, 0xff00ff00, 0xff0000ff, 0xffffff00};
    for (int y = 0; y < h; y++)
        for (int x = 0; x < w; x++) p[(size_t)y * n + (size_t)x] = c[(y >= h / 2) * 2 + (x >= w / 2)];
    return s;
}

static CALayer *
box(CGRect frame, CGColorRef color)
{
    CALayer *l = [CALayer layer];
    l.frame = frame;
    l.backgroundColor = color;
    return l;
}

/* One of everything a commit describes, 280 x 180, y down as Chromium's trees have it. */
static CALayer *
everything(void)
{
    CALayer *root = [CALayer layer];
    root.geometryFlipped = YES;
    root.frame = CGRectMake(0, 0, 280, 180);
    root.contentsScale = 2;

    CALayer *l = box(CGRectMake(10, 10, 60, 40), NULL);   /* a surface at twice the scale */
    l.contents = CFBridgingRelease(quarters(120, 80));
    l.contentsScale = 2;
    l.opaque = YES;
    [root addSublayer:l];

    l = box(CGRectMake(80, 10, 60, 40), NULL);            /* part of one */
    l.contents = CFBridgingRelease(quarters(120, 80));
    l.contentsRect = CGRectMake(0, 0.25, 0.5, 0.5);
    [root addSublayer:l];

    l = box(CGRectMake(30, 30, 60, 40), NULL);            /* half transparent, over the others */
    IOSurfaceRef glass = surface(60, 40, nil);
    fill(glass, 0x80400000);
    l.contents = CFBridgingRelease(glass);
    [root addSublayer:l];

    l = box(CGRectMake(150, 10, 50, 40), rgb(0, .5, .5, 1));
    l.cornerRadius = 10, l.borderWidth = 3, l.borderColor = rgb(1, 1, 0, 1);
    l.opacity = 0.75;
    l.shadowOpacity = .5, l.shadowOffset = CGSizeMake(3, 3), l.shadowRadius = 2;
    [root addSublayer:l];

    CAShapeLayer *shape = [CAShapeLayer layer];           /* outside its (empty) bounds */
    CGMutablePathRef path = CGPathCreateMutable();
    CGPathMoveToPoint(path, NULL, 0, 0);
    CGPathAddCurveToPoint(path, NULL, 20, 60, 30, -40, 50, 30);
    CGPathAddLineToPoint(path, NULL, 0, 40);
    CGPathCloseSubpath(path);
    shape.path = path;
    CGPathRelease(path);
    shape.position = CGPointMake(210, 10);
    shape.fillColor = rgb(1, 0, 1, 1), shape.strokeColor = rgb(0, 0, 0, 1), shape.lineWidth = 2;
    shape.lineDashPattern = @[ @4, @2 ];
    [root addSublayer:shape];

    CAGradientLayer *g = [CAGradientLayer layer];
    g.frame = CGRectMake(10, 80, 60, 40);
    g.colors = @[ (__bridge id)rgb(1, 0, 0, 1), (__bridge id)rgb(0, 0, 1, 1), (__bridge id)rgb(0, 1, 0, 1) ];
    g.locations = @[ @0, @.3, @1 ];
    g.startPoint = CGPointMake(0, 0), g.endPoint = CGPointMake(1, 1);
    [root addSublayer:g];

    CATextLayer *t = [CATextLayer layer];
    t.frame = CGRectMake(80, 80, 60, 40);
    t.string = @"Finch", t.fontSize = 20, t.foregroundColor = rgb(0, 0, 0, 1);
    t.contentsScale = 2;
    [root addSublayer:t];

    CAReplicatorLayer *r = [CAReplicatorLayer layer];
    r.frame = CGRectMake(150, 80, 100, 40);
    r.instanceCount = 4, r.instanceTransform = CATransform3DMakeTranslation(22, 4, 0), r.instanceAlphaOffset = -.2f;
    [r addSublayer:box(CGRectMake(0, 0, 18, 18), rgb(0, 0, 1, 1))];
    [root addSublayer:r];

    l = box(CGRectMake(10, 130, 60, 40), rgb(0, .6, 0, 1)); /* masked, and an image for contents */
    CALayer *mask = [CALayer layer];
    mask.frame = CGRectMake(5, 5, 40, 20);
    mask.cornerRadius = 10, mask.backgroundColor = rgb(0, 0, 0, 1);
    l.mask = mask;
    [root addSublayer:l];

    l = box(CGRectMake(80, 130, 60, 40), rgb(1, 1, 1, 1));
    CGContextRef cg = CGBitmapContextCreate(NULL, 20, 20, 8, 80, CGColorSpaceCreateWithName(kCGColorSpaceSRGB), (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGContextSetRGBFillColor(cg, 1, .5, 0, 1);
    CGContextFillRect(cg, CGRectMake(0, 0, 20, 10));
    l.contents = CFBridgingRelease(CGBitmapContextCreateImage(cg));
    CGContextRelease(cg);
    l.contentsGravity = kCAGravityCenter;
    l.masksToBounds = YES;
    [l addSublayer:box(CGRectMake(40, 20, 60, 60), rgb(0, 0, 0, .5))];
    [root addSublayer:l];

    l = box(CGRectMake(170, 135, 40, 30), rgb(.5, 0, 0, 1)); /* turned, over one that is after it */
    l.transform = CATransform3DMakeRotation(.4, 0, 0, 1);
    l.zPosition = 1;
    [root addSublayer:l];
    [root addSublayer:box(CGRectMake(190, 130, 40, 40), rgb(0, 0, .5, 1))];
    return root;
}

/* Layers in perspective, 280 x 180: ones that cross, some turned away, in spaces of their own. */
static CALayer *
perspective(void)
{
    CALayer *root = [CALayer layer];
    root.frame = CGRectMake(0, 0, 280, 180);
    CATransform3D eye = CATransform3DIdentity;
    eye.m34 = -1.0 / 300;
    root.sublayerTransform = eye;
    CATransform3D m = CATransform3DMakeRotation(.9, 0, 1, 0);

    CALayer *l = box(CGRectMake(20, 100, 70, 60), rgb(1, 0, 0, 1)); /* two that cross */
    l.transform = m;
    [root addSublayer:l];
    l = box(CGRectMake(20, 100, 70, 60), rgb(0, 0, 1, 1));
    l.transform = CATransform3DMakeRotation(-.9, 0, 1, 0);
    [root addSublayer:l];

    CATransformLayer *space = [CATransformLayer layer]; /* a turned space with one nearer than the other */
    space.frame = CGRectMake(110, 100, 60, 60);
    space.transform = CATransform3DMakeRotation(.7, 1, 0, 0);
    for (int i = 0; i < 2; i++) {
        l = box(CGRectMake(10 * i, 10 * i, 40, 40), i ? rgb(0, .6, 0, 1) : rgb(1, .5, 0, 1));
        l.zPosition = i ? -30 : 30;
        [space addSublayer:l];
    }
    [root addSublayer:space];

    CAShapeLayer *shape = [CAShapeLayer layer]; /* with no bounds */
    CGPathRef path = CGPathCreateWithEllipseInRect(CGRectMake(0, 0, 60, 50), NULL);
    shape.path = path;
    CGPathRelease(path);
    shape.position = CGPointMake(200, 100);
    shape.fillColor = rgb(0, .5, .5, 1), shape.strokeColor = rgb(0, 0, 0, 1), shape.lineWidth = 4;
    shape.transform = m;
    [root addSublayer:shape];

    for (int i = 0; i < 2; i++) { /* one side only: the second shows its back, and so nothing */
        l = box(CGRectMake(20 + 40 * i, 20, 30, 50), rgb(.5, 0, .5, 1));
        l.doubleSided = NO;
        l.anchorPointZ = 10;
        l.transform = CATransform3DMakeRotation(i ? M_PI - .4 : .4, 0, 1, 0);
        [root addSublayer:l];
    }

    CAReplicatorLayer *r = [CAReplicatorLayer layer]; /* copies that go away and lose their red */
    r.frame = CGRectMake(120, 20, 50, 50);
    r.instanceCount = 4;
    r.preservesDepth = YES;
    r.instanceTransform = CATransform3DTranslate(CATransform3DMakeRotation(.3, 0, 1, 0), 30, 0, -20);
    r.instanceRedOffset = -.25f, r.instanceBlueOffset = -.1f;
    [r addSublayer:box(CGRectMake(0, 0, 25, 50), rgb(1, .8, 1, 1))];
    [root addSublayer:r];
    return root;
}

/* Layers that change in transitions, each held a quarter of the way, and copies each at a time of its own. */
static CALayer *
before_change(void)
{
    CALayer *root = [CALayer layer];
    root.frame = CGRectMake(0, 0, 280, 180);
    NSArray *types = @[ kCATransitionPush, kCATransitionMoveIn, kCATransitionReveal, kCATransitionFade ];
    for (NSUInteger i = 0; i < 4; i++) {
        CALayer *l = box(CGRectMake(15 + 65 * i, 110, 40, 40), rgb(1, 0, 0, 1));
        l.name = types[i];
        [l addSublayer:box(CGRectMake(10, 10, 10, 10), rgb(1, 1, 0, 1))];
        [root addSublayer:l];
    }
    CAReplicatorLayer *r = [CAReplicatorLayer layer];
    r.frame = CGRectMake(20, 20, 200, 60);
    r.instanceCount = 3, r.instanceDelay = 250000, r.instanceTransform = CATransform3DMakeTranslation(0, 22, 0);
    r.instanceGreenOffset = -.3f;
    [r addSublayer:box(CGRectMake(0, 0, 16, 16), rgb(0, 1, 0, 1))];
    [root addSublayer:r];
    return root;
}

static void
change(CALayer *root)
{
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (CALayer *l in root.sublayers) {
        if (!l.name) {
            CABasicAnimation *a = [CABasicAnimation animationWithKeyPath:@"position.x"];
            a.fromValue = @8, a.toValue = @208, a.duration = 1000000, a.beginTime = CACurrentMediaTime() - 750000;
            [l.sublayers[0] addAnimation:a forKey:@"go"];
            continue;
        }
        l.backgroundColor = rgb(0, 0, 1, 1);
        l.sublayers = @[ box(CGRectMake(20, 20, 15, 15), rgb(0, 1, 0, 1)) ];
        CATransition *t = [CATransition animation];
        t.type = l.name, t.subtype = kCATransitionFromTop;
        t.duration = 1, t.speed = 0, t.timeOffset = .25;
        [l addAnimation:t forKey:nil];
    }
    [CATransaction commit];
}

/* --- the other process --- */

static NSString *
profile(void)
{
    char name[128];
    FRSServiceName(name, sizeof name, getenv(FWS_SOCKET_ENV));
    return [NSString stringWithFormat:@"(version 1)(allow default)(deny network*)(deny file-write*)(deny ipc-posix-shm*)(deny mach-lookup)"
                                       "(allow mach-lookup (global-name \"%s\"))", name];
}

static void
say(NSString *s)
{
    s = [s stringByAppendingString:@"\n"];
    write(STDOUT_FILENO, s.UTF8String, strlen(s.UTF8String));
}

static CAContext *context, *second;
static CALayer *left, *right;
static mach_port_t fence;
static NSMutableArray *buffers;
static NSTimer *timer;
static int commits, starved;

static void
settle(void)
{
    [CATransaction flush];
}

static CAContext *
new_context(CALayer *layer)
{
    CAContext *c = [CAContext contextWithCGSConnection:CGSMainConnectionID() options:@{}];
    c.layer = layer;
    settle();
    return c;
}

/* The next surface that nobody uses, drawn in slowly: a host that showed it meanwhile would show it half done. */
static IOSurfaceRef
next_buffer(void)
{
    for (id b in buffers)
        if (!IOSurfaceIsInUse((__bridge IOSurfaceRef)b)) return (__bridge IOSurfaceRef)b;
    starved++;
    return NULL;
}

static void
command(NSString *line)
{
    NSArray<NSString *> *w = [line componentsSeparatedByString:@" "];
    NSString *what = w[0];
    if ([what isEqual:@"everything"]) {
        context = new_context(everything());
    } else if ([what isEqual:@"perspective"]) {
        context = new_context(perspective());
    } else if ([what isEqual:@"before"]) {
        context = new_context(before_change());
    } else if ([what isEqual:@"change"]) {
        change(context.layer);
    } else if ([what isEqual:@"many"]) {   /* so many surfaces, each a square of its own colour, 16 to a row */
        CALayer *root = [CALayer layer];
        for (int i = 0; i < w[1].intValue; i++) {
            CALayer *l = box(CGRectMake(i % 16 * 10, i / 16 * 10, 10, 10), NULL);
            IOSurfaceRef s = surface(10, 10, nil);
            fill(s, 0xff000000u | (uint32_t)(i + 1) * 0x010203);
            l.contents = CFBridgingRelease(s);
            [root addSublayer:l];
        }
        context = new_context(root);
    } else if ([what isEqual:@"pair"]) {   /* two layers that are always the same colour, by the end of a transaction */
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        CALayer *root = [CALayer layer];
        left = box(CGRectMake(0, 0, 50, 50), rgb(1, 0, 0, 1));
        right = box(CGRectMake(100, 0, 50, 50), rgb(1, 0, 0, 1));
        [root addSublayer:left];
        [root addSublayer:right];
        [CATransaction commit];
        context = new_context(root);
    } else if ([what isEqual:@"flicker"]) { /* they change so many times, from the thread asked for */
        void (^work)(void) = ^{
            for (int i = 0; i < w[2].intValue; i++) {
                CGColorRef c = i % 2 ? rgb(1, 0, 0, 1) : rgb(0, 1, 0, 1);
                [CATransaction begin];
                [CATransaction setDisableActions:YES];
                left.backgroundColor = c;
                usleep(3000);
                right.backgroundColor = c;
                [CATransaction commit];
                usleep(2000);
            }
        };
        if ([w[1] isEqual:@"main"]) work();
        else {
            dispatch_async(dispatch_get_global_queue(0, 0), ^{
                work();
                dispatch_async(dispatch_get_main_queue(), ^{ say(@"flickered"); });
            });
            return;
        }
    } else if ([what isEqual:@"buffers"]) { /* so many, w x h, a new frame every tick */
        buffers = [NSMutableArray array];
        int width = w[2].intValue, height = w[3].intValue, touch = w[5].intValue;
        for (int i = 0; i < w[1].intValue; i++) [buffers addObject:CFBridgingRelease(surface(width, height, nil))];
        CALayer *root = [CALayer layer], *l = [CALayer layer];
        l.anchorPoint = CGPointZero;
        l.bounds = CGRectMake(0, 0, width / 2, height / 2);
        l.contentsScale = 2;
        l.opaque = YES;
        [root addSublayer:l];
        context = new_context(root);
        commits = starved = 0;
        __block uint8_t shade = 0;
        timer = [NSTimer scheduledTimerWithTimeInterval:1 / w[4].doubleValue repeats:YES block:^(NSTimer *t) {
            IOSurfaceRef s = next_buffer();
            if (!s) return;
            shade += 40;
            uint32_t *p = IOSurfaceGetBaseAddress(s);
            size_t n = IOSurfaceGetAllocSize(s) / 4;
            if (touch) {
                memset(p, shade, n * 2);
                usleep(4000);
                memset(p + n / 2, shade, n * 2);
            } else {
                p[0] = shade * 0x10101u;
            }
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            l.contents = (__bridge id)s;
            [CATransaction commit];
            commits++;
        }];
    } else if ([what isEqual:@"stop"]) {
        [timer invalidate];
        struct rusage u;
        getrusage(RUSAGE_SELF, &u);
        say([NSString stringWithFormat:@"%d %d %g", commits, starved, (double)(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + (u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6]);
        return;
    } else if ([what isEqual:@"used"]) {    /* how many surfaces somebody uses */
        int n = 0;
        for (id b in buffers) n += IOSurfaceIsInUse((__bridge IOSurfaceRef)b);
        say([NSString stringWithFormat:@"%d", n]);
        return;
    } else if ([what isEqual:@"host"]) {    /* a context with another in it */
        CALayer *root = box(CGRectMake(0, 0, 200, 100), rgb(.8, .8, .8, 1));
        CALayerHost *h = [CALayerHost layer];
        h.position = CGPointMake(20, 20);
        h.contextId = (uint32_t)w[1].longLongValue;
        [root addSublayer:h];
        context = new_context(root);
        if (!h.contextId) { /* itself */
            h.contextId = context.contextId;
            settle();
        }
    } else if ([what isEqual:@"video"]) {   /* a frame of video, as decoders give them */
        CVPixelBufferRef b = NULL;
        CVPixelBufferCreate(NULL, 64, 48, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                            (__bridge CFDictionaryRef)@{(id)kCVPixelBufferIOSurfacePropertiesKey : @{}}, &b);
        CVPixelBufferLockBaseAddress(b, 0);
        memset(CVPixelBufferGetBaseAddressOfPlane(b, 0), 63, CVPixelBufferGetBytesPerRowOfPlane(b, 0) * 48); /* red, in Rec. 709 */
        uint8_t *c = CVPixelBufferGetBaseAddressOfPlane(b, 1);
        for (size_t i = 0; i < CVPixelBufferGetBytesPerRowOfPlane(b, 1) * 24; i += 2) c[i] = 102, c[i + 1] = 240;
        CVPixelBufferUnlockBaseAddress(b, 0);
        CMVideoFormatDescriptionRef f = NULL;
        CMVideoFormatDescriptionCreateForImageBuffer(NULL, b, &f);
        CMSampleTimingInfo t = {kCMTimeInvalid, kCMTimeZero, kCMTimeInvalid};
        CMSampleBufferRef sample = NULL;
        CMSampleBufferCreateReadyWithImageBuffer(NULL, b, f, &t, &sample);
        AVSampleBufferDisplayLayer *l = [AVSampleBufferDisplayLayer layer];
        l.frame = CGRectMake(0, 0, 64, 48);
        [l enqueueSampleBuffer:sample];
        CFRelease(sample), CFRelease(f), CFRelease(b);
        CALayer *root = [CALayer layer];
        [root addSublayer:l];
        context = new_context(root);
    } else if ([what isEqual:@"backdrop"]) {
        context.layer.backgroundColor = rgb(0, 0, 0, 1);
        settle();
    } else if ([what isEqual:@"move"]) {
        CABasicAnimation *a = [CABasicAnimation animationWithKeyPath:@"position.x"];
        a.fromValue = @25, a.toValue = @225, a.duration = w[1].doubleValue;
        [left addAnimation:a forKey:@"move"];
        settle();
    } else if ([what isEqual:@"second"]) {  /* a second context, for fences */
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        left = box(CGRectMake(0, 0, 50, 50), rgb(1, 0, 0, 1));
        right = box(CGRectMake(100, 0, 50, 50), rgb(1, 0, 0, 1));
        [CATransaction commit];
        context = new_context(left);
        second = new_context(right);
        say([NSString stringWithFormat:@"%u %u", context.contextId, second.contextId]);
        return;
    } else if ([what isEqual:@"fence"]) {   /* one commits with it, then the other */
        fence = [context createFencePort];
        BOOL first = [w[1] isEqual:@"left"];
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        (first ? left : right).backgroundColor = [w[2] isEqual:@"green"] ? rgb(0, 1, 0, 1) : rgb(1, 0, 0, 1);
        __block BOOL told = NO;
        [first ? context : second setFencePort:fence commitHandler:^{ told = YES; }];
        [CATransaction commit];
        settle();
        say([NSString stringWithFormat:@"port %d handler %d", MACH_PORT_VALID(fence), told]);
        return;
    } else if ([what isEqual:@"pass"]) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        right.backgroundColor = rgb(0, 1, 0, 1);
        [second setFencePort:fence];
        mach_port_deallocate(mach_task_self(), fence);
        [CATransaction commit];
    } else if ([what isEqual:@"cancel"]) {
        [context invalidateFences];
    } else if ([what isEqual:@"invalidate"]) {
        [context invalidate];
        context = nil;
    } else if ([what isEqual:@"global"]) {
        static IOSurfaceRef shared, own;
        shared = surface(8, 8, @{@"IOSurfaceIsGlobal" : @YES}), own = surface(8, 8, nil);
        fill(shared, 0x12345678);
        say([NSString stringWithFormat:@"%u %u", IOSurfaceGetID(shared), IOSurfaceGetID(own)]);
        return;
    } else if ([what isEqual:@"sandbox"]) { /* what a GPU process may do: no files, sockets or shared memory by name */
        char *error = NULL;
        int r = w[1].intValue ? sandbox_init_with_parameters(profile().UTF8String, 0, NULL, &error) : 0;
        say([NSString stringWithFormat:@"%d, window server's socket %d", r, FWSConnect()]);
        return;
    }
    settle();
    say([NSString stringWithFormat:@"%u", context.contextId]);
}

static void
other_process(void)
{
    static NSMutableString *in;
    in = [NSMutableString string];
    dispatch_source_t s = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, STDIN_FILENO, 0, dispatch_get_main_queue());
    dispatch_source_set_event_handler(s, ^{
        char buf[512];
        ssize_t n = read(STDIN_FILENO, buf, sizeof buf);
        if (n <= 0) exit(0);
        [in appendString:[[NSString alloc] initWithBytes:buf length:(NSUInteger)n encoding:NSUTF8StringEncoding]];
        for (NSRange r; (r = [in rangeOfString:@"\n"]).length;) {
            NSString *line = [in substringToIndex:r.location];
            [in deleteCharactersInRange:NSMakeRange(0, r.location + 1)];
            command(line);
        }
    });
    dispatch_resume(s);
    [[NSRunLoop mainRunLoop] run];
}

/* --- this one --- */

typedef struct {
    pid_t pid;
    int in, out;
} Other;
static char *self_path;

static Other
start_with(char **args)
{
    int a[2], b[2];
    pipe(a), pipe(b);
    for (int i = 0; i < 2; i++) fcntl(a[i], F_SETFD, FD_CLOEXEC), fcntl(b[i], F_SETFD, FD_CLOEXEC);
    posix_spawn_file_actions_t f;
    posix_spawn_file_actions_init(&f);
    posix_spawn_file_actions_adddup2(&f, a[0], STDIN_FILENO);
    posix_spawn_file_actions_adddup2(&f, b[1], STDOUT_FILENO);
    Other o = {0, a[1], b[0]};
    if (posix_spawn(&o.pid, args[0], &f, NULL, args, environ)) printf("can't start the other process\n");
    close(a[0]), close(b[1]);
    return o;
}

static Other
start(void)
{
    char *args[] = {self_path, "--other", NULL};
    return start_with(args);
}

/* On macOS, whose kernel doesn't take the profiles Finch's libsandbox makes: its own tool, and the
   library paths again, which it doesn't pass on. */
static Other
start_sandboxed(void)
{
    char *args[16] = {"/usr/bin/sandbox-exec", "-p", strdup(profile().UTF8String), "/usr/bin/env"};
    int n = 4;
    for (char **e = environ; *e && n < 13; e++)
        if (!strncmp(*e, "DYLD_", 5)) args[n++] = *e;
    args[n++] = self_path, args[n++] = "--other";
    return start_with(args);
}

static NSString *
answer(Other o)
{
    NSMutableData *d = [NSMutableData data];
    for (char c; read(o.out, &c, 1) == 1 && c != '\n';) [d appendBytes:&c length:1];
    return [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
}

static NSString *
ask(Other o, NSString *line)
{
    line = [line stringByAppendingString:@"\n"];
    write(o.in, line.UTF8String, strlen(line.UTF8String));
    return answer(o);
}

static void
stop(Other o)
{
    close(o.in), close(o.out);
    waitpid(o.pid, NULL, 0);
}

static NSWindow *window;

static void
pump(double seconds)
{
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:seconds];
    for (BOOL more = YES; more;) {
        @autoreleasepool { /* (as an app's run loop has) */
            NSEvent *e = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:until inMode:NSDefaultRunLoopMode dequeue:YES];
            if (e) [NSApp sendEvent:e];
            more = e != nil;
        }
    }
}

/* The window's content on the server's screen: BGRA rows from the top, 600 x 400 pixels (300 x 200 points). */
enum { W = 600, H = 400 };
static NSData *
picture(void)
{
    CGImageRef screen = FWSCopyScreenImage();
    NSData *all = CFBridgingRelease(CGDataProviderCopyData(CGImageGetDataProvider(screen)));
    size_t row = CGImageGetBytesPerRow(screen);
    NSRect f = window.frame;
    size_t x = (size_t)f.origin.x * 2, y = CGImageGetHeight(screen) - (size_t)NSMaxY(f) * 2;
    CGImageRelease(screen);
    NSMutableData *d = [NSMutableData data];
    for (size_t i = 0; i < H; i++) [d appendBytes:(const char *)all.bytes + (y + i) * row + x * 4 length:W * 4];
    return d;
}

/* The pixel at a point of the window, y down. */
static uint32_t
at(NSData *p, int x, int y)
{
    return ((const uint32_t *)p.bytes)[(y * 2) * W + x * 2] & 0xffffff;
}

static uint32_t look(int x, int y) { return at(picture(), x, y); }

/* Turns the run loop until something is so, or for so long. */
static BOOL
until(BOOL (^so)(void))
{
    double end = CACurrentMediaTime() + 20;
    while (!so()) {
        if (CACurrentMediaTime() > end) return NO;
        pump(0.01);
    }
    return YES;
}

static void
save(NSData *p, const char *name)
{
    const char *dir = getenv("FINCH_TEST_PICTURES");
    if (!dir) return;
    CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)p);
    CGImageRef im = CGImageCreate(W, H, 8, 32, W * 4, CGColorSpaceCreateWithName(kCGColorSpaceSRGB), (CGBitmapInfo)kCGImageAlphaNoneSkipFirst | kCGBitmapByteOrder32Little, provider, NULL, false, 0);
    NSData *png = [[[NSBitmapImageRep alloc] initWithCGImage:im] representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    [png writeToFile:[NSString stringWithFormat:@"%s/%s.png", dir, name] atomically:YES];
}

/* How many pixels differ by more than so much. */
static int
differ_by(NSData *a, NSData *b, int more)
{
    const uint8_t *p = a.bytes, *q = b.bytes;
    int n = 0;
    for (size_t i = 0; i < W * H * 4; i += 4)
        if (abs(p[i] - q[i]) > more || abs(p[i + 1] - q[i + 1]) > more || abs(p[i + 2] - q[i + 2]) > more) n++;
    return n;
}

/* By more than rounding. */
static int different(NSData *a, NSData *b) { return differ_by(a, b, 2); }

/* A layer that shows a context, in place of what the window shows. */
static CALayerHost *
show(uint32_t contextId, CGPoint where)
{
    CALayerHost *h = [CALayerHost layer];
    h.position = where;
    h.contextId = contextId;
    window.contentView.layer.sublayers = @[ h ];
    return h;
}

static void
clear(void)
{
    window.contentView.layer.sublayers = nil;
    pump(0.1);
}

static uint32_t number(NSString *s) { return (uint32_t)s.longLongValue; }

static void
test_showing(void)
{
    /* the same tree here, shown as it is */
    CALayer *here = everything();
    window.contentView.layer.sublayers = @[ here ];
    pump(0.3);
    NSData *direct = picture();
    save(direct, "direct");
    clear();
    NSData *empty = picture();

    Other o = start();
    uint32_t contextId = number(ask(o, @"everything"));
    printf("a context has an ID: %d\n", contextId != 0);
    CALayerHost *h = show(contextId, CGPointZero);
    BOOL came = until(^{ return (BOOL)(different(picture(), empty) > 1000); });
    pump(0.3);
    NSData *hosted = picture();
    save(hosted, "hosted");
    printf("it shows: %d, unlike the empty window %d, like the tree itself but for the text's edges %d\n", came, different(hosted, empty) > 1000, different(hosted, direct) < 200);
    printf("the host has no sublayers: %d\n", h.sublayers == nil);

    /* in a layer with y down, as Chromium has it */
    CALayer *flipped = [CALayer layer];
    flipped.geometryFlipped = YES;
    flipped.frame = CGRectMake(0, 0, 300, 200);
    CALayerHost *in = [CALayerHost layer];
    in.contextId = contextId;
    in.position = CGPointMake(0, 200);
    [flipped addSublayer:in];
    window.contentView.layer.sublayers = @[ flipped ];
    pump(0.3);
    printf("the same in a flipped layer: %d\n", different(picture(), hosted) == 0);
    in.position = CGPointZero;
    in.preservesFlip = YES;
    [window.contentView.layer setNeedsDisplay];
    until(^{ return (BOOL)(look(15, 135) == 0xff0000); });
    NSData *kept = picture();
    printf("keeping the flip, the other way up but its pictures not: %d %06x %06x\n", different(kept, direct) > 1000, at(kept, 15, 135), at(kept, 15, 165));
    save(kept, "kept");

    /* two hosts of it, one half the size and half transparent */
    CALayerHost *a = [CALayerHost layer], *b = [CALayerHost layer];
    a.contextId = b.contextId = contextId;
    b.position = CGPointMake(150, 100);
    b.transform = CATransform3DMakeScale(.5, .5, 1);
    b.opacity = .5;
    window.contentView.layer.sublayers = @[ a, b ];
    pump(0.3);
    NSData *two = picture();
    save(two, "two");
    printf("twice: %06x %06x\n", at(two, 15, 20 + 15), at(two, 150 + 8, 10 + 8));
    clear();
    stop(o);
}

/* What is drawn in perspective or in a transition here is so from elsewhere. */
static void
test_depth(void)
{
    NSData *empty = picture();
    for (int turned = 0; turned < 2; turned++) {
        /* (the whole of it in perspective once more) */
        CATransform3D m = CATransform3DIdentity;
        if (turned) {
            m.m34 = -1.0 / 500;
            m = CATransform3DRotate(CATransform3DTranslate(m, 140, 90, 0), .5, 0, 1, 0);
            m = CATransform3DTranslate(m, -140, -90, 0);
        }
        CALayer *around = [CALayer layer];
        around.sublayers = @[ perspective() ];
        around.transform = m;
        window.contentView.layer.sublayers = @[ around ];
        pump(0.3);
        NSData *direct = picture();
        save(direct, turned ? "turned-direct" : "perspective-direct");
        clear();
        Other o = start();
        CALayerHost *h = show(number(ask(o, @"perspective")), CGPointZero);
        h.transform = m;
        until(^{ return (BOOL)(different(picture(), empty) > 1000); });
        pump(0.3);
        NSData *hosted = picture();
        save(hosted, turned ? "turned-hosted" : "perspective-hosted");
        printf("in perspective%s: shows %d, as here %d\n", turned ? ", all turned" : "", different(direct, empty) > 1000,
               differ_by(hosted, direct, turned ? 32 : 2) == 0); /* (turned, the edges' shades differ: the bitmap begins elsewhere) */
        clear();
        stop(o);
    }

    CALayer *here = before_change();
    window.contentView.layer.sublayers = @[ here ];
    pump(0.3);
    NSData *was = picture();
    change(here);
    pump(0.3);
    NSData *direct = picture();
    save(direct, "transition-direct");
    clear();
    Other o = start();
    show(number(ask(o, @"before")), CGPointZero);
    until(^{ return (BOOL)(different(picture(), was) == 0); });
    printf("before a transition as here: %d\n", different(picture(), was) == 0);
    ask(o, @"change");
    until(^{ return (BOOL)(different(picture(), was) > 1000); });
    pump(0.3);
    NSData *hosted = picture();
    save(hosted, "transition-hosted");
    printf("in it: changed %d, as here %d\n", different(direct, was) > 1000, different(hosted, direct) == 0);
    clear();
    stop(o);
}

/* Both colours of the pair in many pictures: how often they differ, and that they change. */
static void
watch_pair(const char *name, int x1, int x2, int y, BOOL (^over)(void))
{
    int torn = 0, changes = 0, pictures = 0;
    uint32_t last = 0;
    double end = CACurrentMediaTime() + 20;
    while (!over() && CACurrentMediaTime() < end) {
        pump(0.004);
        NSData *p = picture();
        uint32_t a = at(p, x1, y), b = at(p, x2, y);
        torn += a != b;
        changes += a != last;
        last = a;
        pictures++;
    }
    printf("%s: torn %d, changes seen %d\n", name, torn, changes > 5 && pictures > 5);
}

static void
test_transactions(void)
{
    Other o = start();
    show(number(ask(o, @"pair")), CGPointMake(20, 20));
    until(^{ return (BOOL)(look(30, 160) == 0xff0000); });
    __block BOOL done = NO;
    write(o.in, "flicker main 200\n", 17);
    dispatch_async(dispatch_get_global_queue(0, 0), ^{ answer(o); done = YES; });
    watch_pair("transactions on the main thread", 30, 130, 160, ^{ return done; });
    done = NO;
    write(o.in, "flicker other 200\n", 18);
    dispatch_async(dispatch_get_global_queue(0, 0), ^{ answer(o); done = YES; });
    watch_pair("on another thread", 30, 130, 160, ^{ return done; });
    clear();
    stop(o);
}

static void
test_buffers(void)
{
    Other o = start();
    uint32_t contextId = number(ask(o, @"buffers 3 200 200 60 1"));
    CALayerHost *h = show(contextId, CGPointZero);
    int torn = 0, changes = 0;
    uint32_t last = 0xffffff;
    /* (two seconds, or as long as a slow machine needs) */
    for (double began = CACurrentMediaTime(); CACurrentMediaTime() < began + (changes > 10 ? 2 : 60);) {
        pump(0.004);
        NSData *p = picture();
        uint32_t top = at(p, 50, 110), bottom = at(p, 50, 190);
        torn += top != bottom;
        changes += top != last;
        last = top;
    }
    NSArray *r = [ask(o, @"stop") componentsSeparatedByString:@" "];
    printf("three buffers in turn: torn %d, changes seen %d, drew many %d\n", torn, changes > 10, [r[0] intValue] > 20);
    pump(0.3);
    printf("the one that shows is in use: %s\n", ask(o, @"used").UTF8String);
    h.contextId = 0;
    pump(0.3);
    clear();
    printf("nobody shows it, but the context has it: %s\n", ask(o, @"used").UTF8String);
    ask(o, @"invalidate");
    printf("without the context: %s\n", ask(o, @"used").UTF8String);
    show(number(ask(o, @"video")), CGPointZero);
    __block uint32_t c = 0;
    until(^{ return (BOOL)((c = look(30, 180)) != 0xffffff); });
    printf("video is red: %d\n", (c >> 16) > 250 && (c >> 8 & 0xff) < 6 && (c & 0xff) < 6);
    clear();
    stop(o);
}

static void
test_nested(void)
{
    Other inner = start(), outer = start();
    uint32_t in = number(ask(inner, @"pair"));
    show(number(ask(outer, [NSString stringWithFormat:@"host %u", in])), CGPointMake(10, 10));
    printf("a context in a context: %d", until(^{ return (BOOL)(look(35, 165) == 0xff0000); }));
    NSData *p = picture();
    printf(" %06x around it %06x\n", at(p, 35, 165), at(p, 12, 185));
    ask(inner, @"flicker main 1");
    printf("the inner one changes: %d\n", until(^{ return (BOOL)(look(35, 165) == 0x00ff00); }));
    ask(outer, @"backdrop");
    printf("the outer one changes: %d", until(^{ return (BOOL)(look(12, 185) == 0); }));
    printf(" %06x\n", look(35, 165));
    ask(inner, @"invalidate");
    printf("the inner one goes: %d\n", until(^{ return (BOOL)(look(35, 165) == 0); }));
    clear();
    show(number(ask(outer, @"host 0")), CGPointMake(10, 10));
    printf("one in itself: %d\n", until(^{ return (BOOL)(look(35, 165) == 0xcccccc); }));
    clear();
    stop(inner), stop(outer);
}

/* More surfaces than a message to the window server holds: each is on its own layer. */
static void
test_many(void)
{
    for (NSNumber *n in @[ @16, @17, @70 ]) {
        Other o = start();
        show(number(ask(o, [NSString stringWithFormat:@"many %@", n])), CGPointMake(10, 10));
        int last = n.intValue - 1;
        BOOL shown = until(^{ return (BOOL)(look(15 + last % 16 * 10, 185 - last / 16 * 10) == (uint32_t)(last + 1) * 0x010203); });
        NSData *p = picture();
        int right = 0;
        for (int i = 0; i <= last; i++) right += at(p, 15 + i % 16 * 10, 185 - i / 16 * 10) == (uint32_t)(i + 1) * 0x010203;
        printf("%d surfaces: shown %d, right %d\n", n.intValue, shown, right);
        clear();
        stop(o);
    }
}

static void
test_local(void)
{
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    CAContext *c;
    @autoreleasepool {
        c = [CAContext localContext];
    }
    c.layer = box(CGRectMake(0, 0, 50, 50), rgb(0, 0, 1, 1));
    show(c.contextId, CGPointMake(20, 20));
    [CATransaction commit];
    printf("a context of the same process: %d", until(^{ return (BOOL)(look(30, 160) == 0x0000ff); }));
    @autoreleasepool {
        printf(", a layer knows its context %d, a window's has none %d\n", c.layer.context == c, window.contentView.layer.context == nil);
        c.layer.backgroundColor = rgb(1, 1, 0, 1);
    }
    printf("changes: %d\n", until(^{ return (BOOL)(look(30, 160) == 0xffff00); }));
    c = nil;
    printf("goes with its last reference: %d\n", until(^{ return (BOOL)(look(30, 160) == 0xffffff); }));
    clear();
}

static void
test_animation(void)
{
    Other o = start();
    show(number(ask(o, @"pair")), CGPointMake(20, 20));
    until(^{ return (BOOL)(look(30, 160) == 0xff0000); });
    /* (as long as a slow machine needs to draw it a good many times) */
    double began = CACurrentMediaTime();
    for (int i = 0; i < 5; i++) pump(0.01), picture();
    double seconds = MAX(1.5, (CACurrentMediaTime() - began) / 5 * 40);
    ask(o, [NSString stringWithFormat:@"move %g", seconds]);
    int back = 0;
    NSMutableSet *seen = [NSMutableSet set];
    int last = 0;
    for (double end = CACurrentMediaTime() + seconds - .2; CACurrentMediaTime() < end;) {
        pump(0.01);
        NSData *p = picture();
        int x = 299;
        while (x && at(p, x, 175) != 0xff0000) x--;   /* (its right edge, or the still one's till it's passed) */
        if (x < last) back++;
        last = x;
        [seen addObject:@(x)];
    }
    printf("an animation there runs: one way %d, in steps %d\n", back == 0, seen.count > 8);
    clear();
    stop(o);
}

static void
test_fences(void)
{
    Other o = start();
    NSArray *ids = [ask(o, @"second") componentsSeparatedByString:@" "];
    CALayerHost *a = [CALayerHost layer], *b = [CALayerHost layer];
    a.contextId = number(ids[0]), b.contextId = number(ids[1]);
    a.position = b.position = CGPointMake(20, 20);
    window.contentView.layer.sublayers = @[ a, b ];
    until(^{ NSData *p = picture(); return (BOOL)(at(p, 30, 160) == 0xff0000 && at(p, 130, 160) == 0xff0000); });
    printf("a commit with a fence: %s\n", ask(o, @"fence left green").UTF8String);
    pump(0.3);
    NSData *p = picture();
    printf("before the other commits: %06x %06x\n", at(p, 30, 160), at(p, 130, 160));
    write(o.in, "pass\n", 5);
    __block int torn = 0;
    BOOL both = until(^{
        NSData *q = picture();
        uint32_t x = at(q, 30, 160), y = at(q, 130, 160);
        torn += x != y;
        return (BOOL)(x == 0x00ff00 && y == 0x00ff00);
    });
    answer(o);
    printf("then both %d, one alone %d\n", both, torn);
    double began = CACurrentMediaTime();
    ask(o, @"fence left red");
    BOOL red = until(^{ return (BOOL)(look(30, 160) == 0xff0000); });
    double took = CACurrentMediaTime() - began;
    printf("a fence that is never passed gives out after a second: %d %d\n", red, took > 0.8);
    ask(o, @"fence left green");
    began = CACurrentMediaTime();
    ask(o, @"cancel");
    red = until(^{ return (BOOL)(look(30, 160) == 0x00ff00); });
    printf("or when it is cancelled: %d %d\n", red, CACurrentMediaTime() - began < 0.8);
    clear();
    stop(o);
}

static void
test_lifetimes(void)
{
    Other o = start();
    show(number(ask(o, @"pair")), CGPointMake(20, 20));
    until(^{ return (BOOL)(look(30, 160) == 0xff0000); });
    ask(o, @"invalidate");
    printf("invalidated: %d\n", until(^{ return (BOOL)(look(30, 160) == 0xffffff); }));
    show(number(ask(o, @"pair")), CGPointMake(20, 20));
    printf("another: %d\n", until(^{ return (BOOL)(look(30, 160) == 0xff0000); }));
    kill(o.pid, SIGKILL);
    printf("its process killed: %d\n", until(^{ return (BOOL)(look(30, 160) == 0xffffff); }));
    stop(o);
    show(0x7e57ab1e, CGPointMake(20, 20));
    pump(0.3);
    printf("an ID nobody has: %06x\n", look(30, 160));
    clear();

    /* a host that is another process and goes first: the surfaces it used are free */
    Other gpu = start(), host = start();
    uint32_t contextId = number(ask(gpu, @"buffers 2 200 200 60 0"));
    CALayerHost *h = show(contextId, CGPointZero);
    pump(0.3);
    h.contextId = number(ask(host, [NSString stringWithFormat:@"host %u", contextId]));
    pump(0.3);
    kill(host.pid, SIGKILL);
    stop(host);
    ask(gpu, @"stop");
    pump(0.2);
    printf("in use after the host went: %s\n", ask(gpu, @"used").UTF8String);
    clear();
    stop(gpu);
}

static void
test_sandbox(void)
{
    Other o = start();
    NSString *got = ask(o, @"sandbox 1");
    if ([got hasPrefix:@"-1"]) {
        stop(o);
        o = start_sandboxed();
        got = ask(o, @"sandbox 0");
    }
    printf("sandboxed: %s\n", got.UTF8String);
    show(number(ask(o, @"everything")), CGPointZero);
    printf("shows its context: %d\n", until(^{ return (BOOL)(look(15, 200 - 162) != 0xffffff); }));
    clear();
    show(number(ask(o, @"buffers 3 200 200 60 1")), CGPointZero);
    pump(0.5);
    printf("draws frames: %d\n", [[ask(o, @"stop") componentsSeparatedByString:@" "][0] intValue] > 10 && look(50, 150) != 0xffffff);
    clear();
    NSArray *ids = [ask(o, @"global") componentsSeparatedByString:@" "];
    IOSurfaceRef s = IOSurfaceLookup(number(ids[0]));
    printf("a global surface by its ID: %d, its pixels %x; one that isn't: %d\n", s != NULL, s ? *(uint32_t *)IOSurfaceGetBaseAddress(s) : 0,
           IOSurfaceLookup(number(ids[1])) != NULL);
    stop(o);
    if (s) CFRelease(s);
    printf("not after its process: %d\n", until(^{
        IOSurfaceRef left = IOSurfaceLookup(number(ids[0]));
        if (left) CFRelease(left);
        return (BOOL)(left == NULL);
    }));
}

/* A process that sends anything at all: its hosts show it as nothing, and live. */
static void
test_nonsense(void)
{
    mach_port_t notify;
    mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &notify);
    mach_port_t c = FRSConnect(notify);
    FRSMessage m;
    FRSReceived r;
    FRSPrepare(&m, FRS_CREATE_CONTEXT);
    FRSCall(&m, c, &r);
    uint32_t contextId = r.m.context;
    show(contextId, CGPointZero);
    pump(0.1);
    srandom(1);
    for (int i = 0; i < 3000; i++) {
        uint32_t words[128];
        for (int k = 0; k < 128; k++) words[k] = random() % 3 ? (uint32_t)random() % 40 : (uint32_t)random() * 2;
        words[0] = 0, words[1] = 1; /* (no colour profile, a layer) */
        if (i % 2) words[2] = 1u << (random() % 32) | 1u << (random() % 32);
        FRSPrepare(&m, FRS_COMMIT);
        m.context = contextId, m.sequence = (uint64_t)i + 1;
        m.data.address = words, m.data.size = (mach_msg_size_t)(8 + random() % (sizeof words - 8));
        m.ports[0].name = c, m.count = 1; /* (not a surface) */
        m.surfaces = i % 5 ? 1 : (uint32_t)random() % 40; /* (or not as many as it says) */
        if (i % 7 == 0) {
            FRSMessage stray = m;
            stray.head.msgh_id = FRS_SURFACES;
            stray.data.address = NULL, stray.data.size = 0;
            stray.sequence += random() % 2;
            FRSSend(&stray, c, MACH_PORT_NULL, 1000);
        }
        FRSSend(&m, c, MACH_PORT_NULL, 1000);
        if (i % 20 == 0) pump(0.001);
    }
    pump(0.3);
    printf("nonsense is survived\n");
    extern void CABackingStoreCollectBlocking(void) __attribute__((weak_import));
    extern mach_port_t CARenderServerGetServerPort(const char *name) __attribute__((weak_import));
    CABackingStoreCollectBlocking();
    printf("spare surfaces collected; a server by a name nobody has: %d\n", CARenderServerGetServerPort("org.finch.nosuch") != MACH_PORT_NULL);
    /* surfaces with less memory than their heights suggest: not drawn, nor read past */
    CGColorSpaceRef rgb = CGColorSpaceCreateDeviceRGB();
    NSDictionary *plane = @{(id)kIOSurfacePlaneWidth : @16, (id)kIOSurfacePlaneHeight : @16, (id)kIOSurfacePlaneBytesPerElement : @1};
    for (NSDictionary *more in @[ @{}, @{(id)kIOSurfaceElementHeight : @1000}, @{(id)kIOSurfacePlaneInfo : @[ plane ]} ]) {
        IOSurfaceRef s = surface(64, [more count] ? 16000 : 64, more);
        memset(IOSurfaceGetBaseAddress(s), 0xff, IOSurfaceGetAllocSize(s));
        uint32_t pixel = 0;
        CGContextRef cg = CGBitmapContextCreate(&pixel, 1, 1, 8, 4, rgb, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
        CALayer *l = [CALayer layer];
        l.bounds = CGRectMake(0, 0, 1, 1);
        l.contents = (__bridge id)s;
        [l renderInContext:cg];
        CGContextFlush(cg);
        printf("surface of %zu bytes: %s\n", IOSurfaceGetAllocSize(s), pixel ? "drawn" : "not drawn");
        CGContextRelease(cg);
        CFRelease(s);
    }
    CGColorSpaceRelease(rgb);
    clear();
}

static double
megabytes(void)
{
    task_vm_info_data_t t;
    mach_msg_type_number_t n = TASK_VM_INFO_COUNT;
    return task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&t, &n) ? 0 : (double)t.phys_footprint / 1048576;
}

static void
rate(int width, int height, int touch)
{
    [window setContentSize:NSMakeSize(width / 2, height / 2)];
    pump(0.3);
    Other o = start();
    CALayerHost *h = show(number(ask(o, [NSString stringWithFormat:@"buffers 3 %d %d 60 %d", width, height, touch])), CGPointZero);
    (void)h;
    pump(0.5);
    struct rusage a, b;
    getrusage(RUSAGE_SELF, &a);
    int frames = 0;
    double memory = megabytes(), began = CACurrentMediaTime();
    uint32_t *(*buffer)(uint32_t, uint32_t *, uint32_t *, uint32_t *) = (uint32_t *(*)(uint32_t, uint32_t *, uint32_t *, uint32_t *))dlsym(RTLD_DEFAULT, "FWSWindowBuffer");
    uint32_t row, last = 0;
    while (CACurrentMediaTime() - began < 5) {
        @autoreleasepool {
            [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.002]];
        }
        pump(0);
        uint32_t now = buffer((uint32_t)window.windowNumber, NULL, NULL, &row)[0];
        frames += now != last;
        last = now;
    }
    double seconds = CACurrentMediaTime() - began;
    getrusage(RUSAGE_SELF, &b);
    double cpu = (double)(b.ru_utime.tv_sec - a.ru_utime.tv_sec + b.ru_stime.tv_sec - a.ru_stime.tv_sec) +
                 (b.ru_utime.tv_usec - a.ru_utime.tv_usec + b.ru_stime.tv_usec - a.ru_stime.tv_usec) / 1e6;
    NSArray *r = [ask(o, @"stop") componentsSeparatedByString:@" "];
    printf("%d x %d%s: %.1f frames drawn a second here, %.1f commits there (%s with no free buffer), %.2f ms CPU a frame here, memory %+.0f MB\n", width, height,
           touch ? ", all pixels new" : "", frames / seconds, [r[0] doubleValue] / (seconds + .5), [r[1] UTF8String], cpu * 1000 / MAX(frames, 1), megabytes() - memory);
    clear();
    stop(o);
}

int
main(int argc, char **argv)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        self_path = argv[0];
        if (argc > 1 && !strcmp(argv[1], "--other")) other_process();
        BOOL rates = argc > 1 && !strcmp(argv[1], "--rate");
        if (rates) argc--, argv++;
        const char *server = argc > 1 ? argv[1] : "/usr/libexec/finch-windowserver";
        char sock[64];
        snprintf(sock, sizeof sock, "/tmp/finch-layers.%d", getpid());
        setenv(FWS_SOCKET_ENV, sock, 1);
        pid_t pid;
        char *args[] = {(char *)server, "--headless", "--size", rates ? "2000x1200" : "800x600", "--scale", "2", NULL};
        posix_spawn_file_actions_t quiet;
        posix_spawn_file_actions_init(&quiet);
        posix_spawn_file_actions_addopen(&quiet, STDOUT_FILENO, "/dev/null", O_WRONLY, 0);
        if (posix_spawn(&pid, server, &quiet, NULL, args, environ)) {
            printf("can't start %s\n", server);
            return 1;
        }
        for (int i = 0; i < 100 && !FWSConnect(); i++) usleep(20000);
        Dl_info lib;
        dladdr((__bridge void *)[CALayerHost class], &lib);
        fprintf(stderr, "%s\n", lib.dli_fname);
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        [NSApp finishLaunching];
        window = [[NSWindow alloc] initWithContentRect:NSMakeRect(100, 100, 300, 200) styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
        window.backgroundColor = NSColor.whiteColor;
        window.contentView.wantsLayer = YES;
        [window orderFrontRegardless];
        pump(0.3);
        [CATransaction setDisableActions:YES];
        if (rates) {
            rate(1280, 720, 0);
            rate(2560, 1440, 0);
            rate(2560, 1440, 1);
            rate(3840, 2160, 0);
        } else {
            test_showing();
            test_depth();
            test_transactions();
            test_buffers();
            test_nested();
            test_many();
            test_local();
            test_animation();
            test_fences();
            test_lifetimes();
            test_sandbox();
            test_nonsense();
        }
        kill(pid, SIGTERM);
        waitpid(pid, NULL, 0);
        unlink(sock);
    }
    return 0;
}
