/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Which way up the layers of views are: a flipped view's layer has its geometry flipped, and pictures, drawings and
 * sublayers in it are upright and counted from the top. Compare with Apple's; nothing is shown.
 */
#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>

@interface View : NSView
@property BOOL down;
@end
@implementation View
- (BOOL)isFlipped { return self.down; }
@end

@interface Drawer : NSObject <CALayerDelegate>
@end
@implementation Drawer
- (void)drawLayer:(CALayer *)l inContext:(CGContextRef)c
{
    CGContextSetRGBFillColor(c, 1, 0, 0, 1);
    CGContextFillRect(c, CGRectMake(0, 0, l.bounds.size.width, 10));
}
@end

static CGContextRef
bitmap(int size)
{
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(NULL, size, size, 8, 0, space, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(space);
    return c;
}

/* blue in its upper half */
static id
picture(void)
{
    CGContextRef c = bitmap(40);
    CGContextSetRGBFillColor(c, 0, 0, 1, 1);
    CGContextFillRect(c, CGRectMake(0, 20, 40, 20));
    CGImageRef image = CGBitmapContextCreateImage(c);
    CGContextRelease(c);
    return CFBridgingRelease(image);
}

static void
show(NSView *v)
{
    [CATransaction flush];
    CGContextRef c = bitmap(100);
    [v displayRectIgnoringOpacity:v.bounds inContext:[NSGraphicsContext graphicsContextWithCGContext:c flipped:NO]];
    for (int y = 5; y < 100; y += 10) {
        const uint8_t *p = (const uint8_t *)CGBitmapContextGetData(c) + (size_t)y * CGBitmapContextGetBytesPerRow(c) + 20 * 4;
        printf(" %s", p[3] < 128 ? "-" : p[0] > 128 ? "red" : p[2] > 128 ? "blue" : "?");
    }
    printf("\n");
    CGContextRelease(c);
}

int
main(void)
{
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        Drawer *drawer = [Drawer new];
        NSArray *kinds = @[ @"contents", @"drawing", @"a sublayer's contents", @"a sublayer's drawing" ];
        for (int down = 0; down < 2; down++) {
            for (int hosting = 0; hosting < 2; hosting++) {
                View *v = [[View alloc] initWithFrame:NSMakeRect(0, 0, 100, 100)];
                v.down = down;
                if (hosting)
                    v.layer = [CALayer layer];
                v.wantsLayer = YES;
                CALayer *s = [CALayer layer];
                [v.layer addSublayer:s];
                printf("flipped %d, its own layer %d: geometry %d, contents %d, a sublayer's %d %d\n", down, hosting, v.layer.geometryFlipped,
                       v.layer.contentsAreFlipped, s.geometryFlipped, s.contentsAreFlipped);
            }
            for (NSUInteger kind = 0; kind < kinds.count; kind++) {
                View *v = [[View alloc] initWithFrame:NSMakeRect(0, 0, 100, 100)];
                v.down = down;
                CALayer *l = [CALayer layer], *s = [CALayer layer], *made = kind < 2 ? l : s;
                v.layer = l;
                v.wantsLayer = YES;
                l.bounds = CGRectMake(0, 0, 100, 100);
                s.frame = CGRectMake(0, 0, 100, 40);
                if (made == s)
                    [l addSublayer:s];
                if (kind % 2) {
                    made.delegate = drawer;
                    [made setNeedsDisplay];
                } else {
                    made.contents = picture();
                }
                printf("flipped %d, %s:", down, [kinds[kind] UTF8String]);
                show(v);
            }
        }
    }
    return 0;
}
