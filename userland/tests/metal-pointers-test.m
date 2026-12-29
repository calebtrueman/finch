/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Pointers to functions where a GPU may do anything: Finch's device alone. Calls from too deep end the buffer with Metal's own error; a null and a function
 * of another type give zeros, and so does an index outside the table; what would take too much room to put together is refused.
 */
#import "metal-device.h"
#import <Foundation/Foundation.h>

static id<MTLDevice> dev;
static id<MTLLibrary> lib;

static NSString *const kSource = @"#include <metal_stdlib>\n"
"using namespace metal;\n"
"typedef visible_function_table<float(float, uint)> Table;\n"
"[[visible]] float twice(float v, uint i) { return v * 2; }\n"
"[[visible]] float other(uint i) { return i; }\n"
"typedef visible_function_table<float(float, uint, device void *)> Deep;\n"
"[[visible]] float again(float v, uint i, device void *t) { if (v < 1) return i; return (*(device Deep *)t)[0](v - 1, i, t) + 1; }\n"
"[[visible]] float4 looked(texture2d<float> t, sampler s, float2 at) { return t.sample(s, at); }\n"
"kernel void call(device float *out [[buffer(0)]], Table t [[buffer(1)]], uint i [[thread_position_in_grid]]) { out[i] = t[i](i + 1, i); }\n"
"kernel void deep(device float *out [[buffer(0)]], device Deep *t [[buffer(1)]], constant float &levels [[buffer(2)]], uint i [[thread_position_in_grid]]) { out[i] = t[0][0](i < 4 ? levels : 0, i, t); }\n"
"kernel void look(device float *out [[buffer(0)]], visible_function_table<float4(texture2d<float>, sampler, float2)> l [[buffer(1)]], texture2d<float> x [[texture(0)]], uint i [[thread_position_in_grid]]) {\n"
"  constexpr sampler s(filter::linear); out[i] = l[0](x, s, float2(i / 8.0, 0.5)).x; }\n";

static const char *
said(NSError *e)
{
    return e ? [NSString stringWithFormat:@"%@ %ld: %@", e.domain, (long)e.code, [e.localizedDescription componentsSeparatedByString:@"\n"][0]].UTF8String : "no error";
}
static id<MTLComputePipelineState>
pipeline(NSString *kernel, NSArray *names, NSUInteger depth)
{
    MTLComputePipelineDescriptor *d = [[MTLComputePipelineDescriptor alloc] init];
    d.computeFunction = [lib newFunctionWithName:kernel], d.maxCallStackDepth = depth;
    NSMutableArray *all = [NSMutableArray array];
    for (NSString *n in names) {
        /* ("again:3" is one of the same with another name) */
        MTLFunctionDescriptor *f = [MTLFunctionDescriptor functionDescriptor];
        f.name = [n componentsSeparatedByString:@":"][0], f.specializedName = n;
        [all addObject:[lib newFunctionWithDescriptor:f error:NULL]];
    }
    d.linkedFunctions = [MTLLinkedFunctions linkedFunctions], d.linkedFunctions.functions = all;
    NSError *e = nil;
    id<MTLComputePipelineState> p = [dev newComputePipelineStateWithDescriptor:d options:0 reflection:nil error:&e];
    if (e) printf("%s: %s, %s\n", kernel.UTF8String, p ? "made" : "nil", said(e));
    return p;
}
static id<MTLVisibleFunctionTable>
table(id<MTLComputePipelineState> p, NSArray *names)
{
    MTLVisibleFunctionTableDescriptor *d = [[MTLVisibleFunctionTableDescriptor alloc] init];
    d.functionCount = names.count;
    id<MTLVisibleFunctionTable> t = [p newVisibleFunctionTableWithDescriptor:d];
    NSUInteger i = 0;
    for (NSString *n in names) [t setFunction:n.length ? [p functionHandleWithName:n] : nil atIndex:i++];
    return t;
}
static void
go(const char *what, id<MTLComputePipelineState> p, void (^set)(id<MTLComputeCommandEncoder> e))
{
    id<MTLBuffer> out = [dev newBufferWithLength:32 options:0];
    id<MTLCommandBuffer> b = [[dev newCommandQueue] commandBuffer];
    id<MTLComputeCommandEncoder> e = [b computeCommandEncoder];
    [e setComputePipelineState:p], [e setBuffer:out offset:0 atIndex:0], set(e);
    [e dispatchThreads:MTLSizeMake(8, 1, 1) threadsPerThreadgroup:MTLSizeMake(8, 1, 1)], [e endEncoding], [b commit], [b waitUntilCompleted];
    printf("%s:", what);
    for (int i = 0; !b.error && i < 8; i++) printf(" %g", (double)((float *)out.contents)[i]);
    printf(" (%s)\n", said(b.error));
}

int
main(void)
{
    @autoreleasepool {
        dev = TEST_DEVICE_FOR("pointers");
        NSError *error = nil;
        if (!(lib = [dev newLibraryWithSource:kSource options:nil error:&error])) return printf("%s\n", said(error)), 1;
        id<MTLComputePipelineState> p = pipeline(@"call", @[ @"twice", @"other" ], 1);
        id<MTLVisibleFunctionTable> t = table(p, @[ @"twice", @"", @"other", @"twice" ]);
        go("a null, another type, outside", p, ^(id<MTLComputeCommandEncoder> e) { [e setVisibleFunctionTable:t atBufferIndex:1]; });
        go("no table", p, ^(id<MTLComputeCommandEncoder> e) { [e setVisibleFunctionTable:nil atBufferIndex:1]; });
        for (NSUInteger depth = 1; depth <= 5; depth += 2) {
            p = pipeline(@"deep", @[ @"again" ], depth), t = table(p, @[ @"again" ]);
            MTLResourceID it = t.gpuResourceID;
            id<MTLBuffer> held = [dev newBufferWithBytes:&it length:sizeof it options:0];
            for (float levels = 0; levels < 5; levels += 2)
                go([NSString stringWithFormat:@"%g levels, %lu allowed", (double)levels + 1, (unsigned long)depth].UTF8String, p, ^(id<MTLComputeCommandEncoder> e) {
                  [e setBuffer:held offset:0 atIndex:1], [e setBytes:&levels length:4 atIndex:2], [e useResource:t usage:MTLResourceUsageRead];
                });
        }
        NSMutableArray *many = [NSMutableArray array];
        for (int i = 0; i < 100; i++) [many addObject:[NSString stringWithFormat:@"again:%d", i]];
        printf("a hundred, one level: %d\n", pipeline(@"deep", many, 1) != nil);
        printf("a hundred, five levels: %d\n", pipeline(@"deep", many, 5) != nil);
        p = pipeline(@"look", @[ @"looked" ], 1), t = table(p, @[ @"looked" ]);
        MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR32Float width:8 height:1 mipmapped:NO];
        id<MTLTexture> x = [dev newTextureWithDescriptor:td];
        [x replaceRegion:MTLRegionMake2D(0, 0, 8, 1) mipmapLevel:0 withBytes:(float[8]){1, 2, 4, 8, 16, 32, 64, 128} bytesPerRow:32];
        go("a sampler from the source", p, ^(id<MTLComputeCommandEncoder> e) { [e setVisibleFunctionTable:t atBufferIndex:1], [e setTexture:x atIndex:0]; });
    }
    return 0;
}
