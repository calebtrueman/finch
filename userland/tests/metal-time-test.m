/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Work that takes long, or never ends, on Finch's software device: how it's stopped, and that nothing else waits for it. For that device alone
 * (a real GPU would stop drawing the screen). Prints what has to hold, with no times, so that a slow machine prints the same.
 */
#import "metal-device.h"
#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <pthread/qos.h>

static id<MTLDevice> dev;
static id<MTLLibrary> library;
static void (*setLimit)(id<MTLCommandQueue>, NSTimeInterval);

static NSString *const kSource = @"#include <metal_stdlib>\n"
"using namespace metal;\n"
"kernel void endless(device float *out [[buffer(0)]], uint i [[thread_position_in_grid]]) { float x = i; while (x > -1) x = abs(cos(x)); out[i] = x; }\n"
"kernel void round_and_round(device uint *out [[buffer(0)]], constant uint &n [[buffer(1)]], uint i [[thread_position_in_grid]]) { uint x = i, y = 0; while (x != n) x = (x + 1) % 4099, y ^= x; out[i] = y; }\n"
"kernel void long_way(device float *out [[buffer(0)]], constant uint &n [[buffer(1)]], uint i [[thread_position_in_grid]]) {\n"
"  float x = i; for (uint k = 0; k < n; k++) x = abs(cos(x)); out[i] = x; }\n"
"kernel void quick(device float *out [[buffer(0)]], uint i [[thread_position_in_grid]]) { out[i] = i; }\n"
"vertex float4 whole(uint v [[vertex_id]]) { return float4(v & 1 ? 3 : -1, v & 2 ? 3 : -1, 0, 1); }\n"
"fragment float4 endless_fragment(float4 at [[position]]) { float x = at.x; while (x > -1) x = abs(cos(x)); return x; }\n";

static double now(void) { return (double)clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e9; }
static id<MTLCommandBuffer>
start(id<MTLCommandQueue> queue, NSString *name, uint32_t n, NSUInteger threads)
{
    id<MTLComputePipelineState> p = [dev newComputePipelineStateWithFunction:[library newFunctionWithName:name] error:NULL];
    id<MTLBuffer> out = [dev newBufferWithLength:threads * 4 options:0];
    id<MTLCommandBuffer> b = [queue commandBuffer];
    id<MTLComputeCommandEncoder> e = [b computeCommandEncoder];
    [e setComputePipelineState:p], [e setBuffer:out offset:0 atIndex:0], [e setBytes:&n length:4 atIndex:1];
    [e dispatchThreads:MTLSizeMake(threads, 1, 1) threadsPerThreadgroup:MTLSizeMake(32, 1, 1)], [e endEncoding];
    [b commit];
    return b;
}
static void
finish(const char *what, id<MTLCommandBuffer> b, double from, double most)
{
    [b waitUntilCompleted];
    double took = now() - from;
    fprintf(stderr, "%s: %.2f s\n", what, took);
    printf("%s: status %lu, %s %ld%s\n", what, (unsigned long)b.status, b.error.domain.UTF8String ?: "no error", (long)b.error.code, took < most ? "" : ", but late");
}

int
main(void)
{
    @autoreleasepool {
        dev = TEST_DEVICE_FOR("time");
        *(void **)&setLimit = dlsym(RTLD_DEFAULT, "FinchMTLCommandQueueSetTimeLimit");
        NSError *error = nil;
        if (!setLimit || !(library = [dev newLibraryWithSource:kSource options:nil error:&error]))
            return printf("%s\n", error.localizedDescription.UTF8String ?: "no limits"), 1;
        id<MTLCommandQueue> free = [dev newCommandQueue], limited = [dev newCommandQueue];
        double t = now();
        /* with no limit: what goes round in circles is found out (by the 10 s of a processor's time that are the last resort, it would be late) */
        finish("never ends", start(free, @"endless", 0, 4096), t, 9.5), t = now();
        finish("goes round", start(free, @"round_and_round", 5000, 4096), t, 9.5), t = now();
        finish("takes long, and ends", start(free, @"long_way", 12000000, 32), t, 1000), t = now();
        setLimit(limited, 1);
        finish("takes long, with a limit", start(limited, @"long_way", 12000000, 4096), t, 3), t = now();
        finish("then", start(limited, @"quick", 0, 4096), t, 3), t = now();
        /* many short ones are as long as one that isn't */
        finish("many threads, with a limit", start(limited, @"long_way", 20000, 1 << 20), t, 3), t = now();
        {
            MTLRenderPipelineDescriptor *d = [[MTLRenderPipelineDescriptor alloc] init];
            d.vertexFunction = [library newFunctionWithName:@"whole"], d.fragmentFunction = [library newFunctionWithName:@"endless_fragment"];
            d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
            id<MTLRenderPipelineState> p = [dev newRenderPipelineStateWithDescriptor:d error:NULL];
            MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:300 height:300 mipmapped:NO];
            td.usage = MTLTextureUsageRenderTarget;
            MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
            pass.colorAttachments[0].texture = [dev newTextureWithDescriptor:td];
            id<MTLCommandBuffer> b = [limited commandBuffer];
            id<MTLRenderCommandEncoder> e = [b renderCommandEncoderWithDescriptor:pass];
            [e setRenderPipelineState:p], [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3], [e endEncoding], [b commit];
            finish("a draw that never ends, with a limit", b, t, 3);
        }
        /* waiting for an event isn't the buffer's own time */
        id<MTLSharedEvent> event = [dev newSharedEvent];
        id<MTLCommandBuffer> b = [limited commandBuffer];
        [b encodeWaitForEvent:event value:1], [[b blitCommandEncoder] endEncoding], [b commit];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 1500 * NSEC_PER_MSEC), dispatch_get_global_queue(0, 0), ^{ event.signaledValue = 1; });
        finish("waits for an event, with a limit", b, now(), 1000);
        /* others go on meanwhile, on this queue's threads' account */
        setLimit(limited, 4);
        id<MTLCommandBuffer> bad = start(limited, @"long_way", 2000000000, 4096);
        while (bad.status < MTLCommandBufferStatusScheduled)
            usleep(1000);
        usleep(200000);
        int done = 0;
        double most = 0;
        while (bad.status < MTLCommandBufferStatusCompleted && done < 50) {
            t = now();
            [start(free, @"long_way", 2000, 8192) waitUntilCompleted];
            most = MAX(most, now() - t), done++;
        }
        fprintf(stderr, "%d meanwhile, the slowest in %.0f ms\n", done, most * 1000);
        printf("others meanwhile: %s\n", done >= 5 ? "go on" : "are held up");
        finish("the bad one", bad, now(), 1000);
        __block qos_class_t at = 0;
        b = [free commandBuffer];
        [b addCompletedHandler:^(id<MTLCommandBuffer> it) { at = qos_class_self(); }];
        [b commit], [b waitUntilCompleted];
        printf("below an app's main thread: %d\n", at && at < QOS_CLASS_USER_INITIATED);
    }
    return 0;
}
