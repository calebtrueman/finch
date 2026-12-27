/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-metal-window-test: Metal's drawings on the screen of a headless Finch window server: a
 * CAMetalLayer an app draws in from its own thread, and MetalKit's view at its rate and when
 * asked. What the server's picture of the screen shows is checked. Finch-only: compare with
 * metal-window-test.expected.
 *
 *   finch-metal-window-test [path to finch-windowserver]
 */
#import <AppKit/AppKit.h>
#import <MetalKit/MetalKit.h>
#import <QuartzCore/QuartzCore.h>
#include "../WindowServer/FinchRSProtocol.h"
#include <fcntl.h>
#include <mach-o/getsect.h>
#include <signal.h>
#include <spawn.h>
#include <stdatomic.h>
#include <sys/wait.h>

extern char **environ;
extern const struct mach_header_64 _mh_execute_header;
bool FWSConnect(void);
CGImageRef FWSCopyScreenImage(void);

static NSWindow *window;
static id<MTLDevice> dev;
static id<MTLCommandQueue> queue;
static id<MTLRenderPipelineState> pipeline;

static void
pump(double seconds)
{
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:seconds];
    for (BOOL more = YES; more;) {
        @autoreleasepool {
            NSEvent *e = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:until inMode:NSDefaultRunLoopMode dequeue:YES];
            if (e)
                [NSApp sendEvent:e];
            more = e != nil;
        }
    }
}

/* The color at a point of the window, y down; the picture has two pixels a point. */
static uint32_t
at(int x, int y)
{
    CGImageRef screen = FWSCopyScreenImage();
    NSData *all = CFBridgingRelease(CGDataProviderCopyData(CGImageGetDataProvider(screen)));
    NSRect f = window.frame;
    size_t px = ((size_t)f.origin.x + (size_t)x) * 2, py = CGImageGetHeight(screen) - (size_t)NSMaxY(f) * 2 + (size_t)y * 2;
    uint32_t v;
    memcpy(&v, (const char *)all.bytes + py * CGImageGetBytesPerRow(screen) + px * 4, 4);
    CGImageRelease(screen);
    return v & 0xffffff;
}
/* (what a color shows as goes through the screen's space: only which one it is is said) */
static const char *
named(uint32_t c)
{
    int r = c >> 16 & 255, g = c >> 8 & 255, b = c & 255;
    return r > 200 && g > 200 && b > 200 ? "white" : r > 150 && g < 100 && b < 100 ? "red" : g > 120 && r < 140 && b < 130 ? "green" : b > 150 && r < 100 && g < 100 ? "blue"
         : r < 40 && g < 40 && b < 40 ? "black" : "another color";
}
static void
look(const char *what)
{
    printf("%s: outside %s, corner %s, middle %s\n", what, named(at(10, 10)), named(at(45, 45)), named(at(150, 110)));
}

/* A colored triangle in the middle of a pass. */
static void
encode(id<MTLCommandBuffer> b, MTLRenderPassDescriptor *pass, simd_float4 color)
{
    const simd_float4 v[3][2] = {{{-0.6f, -0.6f, 0.5f, 1}, color}, {{0.6f, -0.6f, 0.5f, 1}, color}, {{0, 0.8f, 0.5f, 1}, color}};
    id<MTLRenderCommandEncoder> e = [b renderCommandEncoderWithDescriptor:pass];
    [e setRenderPipelineState:pipeline];
    [e setVertexBytes:v length:sizeof v atIndex:0];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [e endEncoding];
}

static void
test_layer(void)
{
    NSView *view = [[NSView alloc] initWithFrame:NSMakeRect(40, 40, 220, 120)];
    CAMetalLayer *layer = [CAMetalLayer layer];
    layer.device = dev, layer.drawableSize = CGSizeMake(440, 240);
    view.layer = layer, view.wantsLayer = YES;
    [window.contentView addSubview:view];
    pump(0.2);
    for (int transaction = 0; transaction < 2; transaction++) {
        __block atomic_int shown = 0, early = 0;
        layer.presentsWithTransaction = transaction;
        void (^frames)(void) = ^{
            for (int i = 0; i < 20; i++)
                @autoreleasepool {
                    id<CAMetalDrawable> d = [layer nextDrawable];
                    if (!d)
                        printf("no drawable\n");
                    [d addPresentedHandler:^(id<MTLDrawable> x) { atomic_fetch_add(x.presentedTime > 0 ? &shown : &early, 1); }];
                    MTLRenderPassDescriptor *r = [MTLRenderPassDescriptor new];
                    r.colorAttachments[0].texture = d.texture, r.colorAttachments[0].loadAction = MTLLoadActionClear, r.colorAttachments[0].storeAction = MTLStoreActionStore;
                    r.colorAttachments[0].clearColor = i == 19 ? MTLClearColorMake(transaction, 0, !transaction, 1) : MTLClearColorMake(0, 0, 0, 1);
                    id<MTLCommandBuffer> b = [queue commandBuffer];
                    encode(b, r, i == 19 ? (simd_float4){0, 1, 0, 1} : (simd_float4){0, 0, 0, 1});
                    if (transaction)
                        [b commit], [d present];
                    else
                        [b presentDrawable:d], [b commit];
                }
        };
        if (transaction)
            frames();
        else
            [NSThread detachNewThreadWithBlock:frames];
        for (int i = 0; i < 100 && shown + early < 20; i++)
            pump(0.02);
        pump(0.2);
        printf("transaction %d: %d frames, some shown %d\n", transaction, shown + early, shown > 0);
        look("layer");
    }
    [view removeFromSuperview];
    pump(0.2);
    look("no layer");
}

@interface Scene : NSObject <MTKViewDelegate> {
@public
    int draws;
    simd_float4 color;
}
@end
@implementation Scene
- (void)drawInMTKView:(MTKView *)view
{
    draws++;
    id<MTLCommandBuffer> b = [queue commandBuffer];
    encode(b, view.currentRenderPassDescriptor, color);
    [b presentDrawable:view.currentDrawable];
    [b commit];
}
- (void)mtkView:(MTKView *)view drawableSizeWillChange:(CGSize)size { printf("size %g %g\n", size.width, size.height); }
@end

static void
test_view(void)
{
    MTKView *view = [[MTKView alloc] initWithFrame:NSMakeRect(40, 40, 220, 120) device:dev];
    Scene *scene = [Scene new];
    view.delegate = scene, view.clearColor = MTLClearColorMake(1, 0, 0, 1), view.preferredFramesPerSecond = 30;
    scene->color = (simd_float4){0, 0, 1, 1};
    [window.contentView addSubview:view];
    printf("drawable %g %g\n", view.drawableSize.width, view.drawableSize.height);
    pump(1);
    printf("at 30 a second %d\n", scene->draws > 10 && scene->draws <= 40);
    look("view");
    view.paused = YES;
    pump(0.1);
    int n = scene->draws;
    pump(0.3);
    printf("paused: %d\n", scene->draws - n);
    scene->color = (simd_float4){0, 1, 0, 1};
    [view draw];
    pump(0.2);
    printf("told to draw: %d\n", scene->draws - n);
    look("view");
    view.enableSetNeedsDisplay = YES;
    pump(0.2);
    n = scene->draws;
    pump(0.3);
    printf("by need, and there's none: %d\n", scene->draws - n);
    scene->color = (simd_float4){0, 0, 0, 1};
    view.needsDisplay = YES;
    pump(0.3);
    printf("by need: %d\n", scene->draws - n);
    look("view");
    n = scene->draws;
    [view setFrameSize:NSMakeSize(200, 120)];
    pump(0.3);
    printf("another size: %d\n", scene->draws > n);
    [view removeFromSuperview];
    pump(0.1);
}

int
main(int argc, char **argv)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        setenv("FINCH_METAL_SOFTWARE", "1", 1);
        const char *server = argc > 1 ? argv[1] : "/usr/libexec/finch-windowserver";
        char sock[64];
        snprintf(sock, sizeof sock, "/tmp/finch-metal.%d", getpid());
        setenv(FWS_SOCKET_ENV, sock, 1);
        pid_t pid;
        char *args[] = {(char *)server, "--headless", "--size", "800x600", "--scale", "2", NULL};
        posix_spawn_file_actions_t quiet;
        posix_spawn_file_actions_init(&quiet);
        posix_spawn_file_actions_addopen(&quiet, STDOUT_FILENO, "/dev/null", O_WRONLY, 0);
        if (posix_spawn(&pid, server, &quiet, NULL, args, environ)) {
            printf("can't start %s\n", server);
            return 1;
        }
        for (int i = 0; i < 100 && !FWSConnect(); i++)
            usleep(20000);
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        [NSApp finishLaunching];
        window = [[NSWindow alloc] initWithContentRect:NSMakeRect(100, 100, 300, 200) styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
        window.backgroundColor = NSColor.whiteColor;
        window.contentView.wantsLayer = YES;
        [window orderFrontRegardless];
        pump(0.3);

        dev = MTLCreateSystemDefaultDevice();
        queue = [dev newCommandQueue];
        unsigned long size = 0;
        const uint8_t *data = getsectiondata(&_mh_execute_header, "__DATA", "__metallib", &size);
        id<MTLLibrary> library = [dev newLibraryWithData:dispatch_data_create(data, size, NULL, NULL) error:NULL];
        MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
        d.vertexFunction = [library newFunctionWithName:@"plain"], d.fragmentFunction = [library newFunctionWithName:@"colored"];
        d.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
        NSError *error = nil;
        pipeline = [dev newRenderPipelineStateWithDescriptor:d error:&error];
        printf("%s, pipeline %d\n", dev.name.UTF8String, pipeline != nil);
        if (pipeline)
            test_layer(), test_view();
        kill(pid, SIGTERM);
        waitpid(pid, NULL, 0);
        unlink(sock);
    }
    return 0;
}
