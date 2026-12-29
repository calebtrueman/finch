/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Many small draws in a pass, which Finch's software device puts together and shares out by tiles: the pictures, the depths, the counts of samples
 * and what functions wrote have to be what they are with a barrier after every draw, bit by bit. For that device alone: a GPU's own order between
 * draws isn't what this is about.
 */
#import "metal-device.h"
#import <Foundation/Foundation.h>

enum { W = 211, H = 157, DRAWS = 400 };
static id<MTLDevice> dev;
static id<MTLLibrary> library;

static NSString *const kSource = @"#include <metal_stdlib>\n"
"using namespace metal;\n"
"struct One { float2 at; float size, turn, z; float4 color; uint points; };\n"
"struct Out { float4 position [[position]]; float4 color; float size [[point_size]]; };\n"
"vertex Out corner(uint v [[vertex_id]], uint i [[instance_id]], constant One &o [[buffer(0)]]) {\n"
"  float a = o.turn + v * 2.399 + i, r = o.size * (1 + 0.3 * (v % 3)); Out out; out.position = float4(o.at + r * float2(cos(a), sin(a)), saturate(o.z + 0.1 * sin(a)), 1);\n"
"  out.color = o.color * (0.6 + 0.4 * sin(a * 3)); out.size = 1 + v * 3; return out; }\n"
"struct Point { float4 position [[position]]; float4 color; };\n"
"fragment float4 plain(Point in [[stage_in]]) { return in.color; }\n"
"fragment float4 holes(Point in [[stage_in]]) { if ((uint(in.position.x) ^ uint(in.position.y)) & 2) discard_fragment(); return in.color; }\n"
"fragment float4 reads(Point in [[stage_in]], float4 was [[color(0)]]) { return fract(was * 1.7 + in.color); }\n"
"fragment float4 writes(Point in [[stage_in]], device uint *last [[buffer(0), raster_order_group(0)]], constant uint &n [[buffer(1)]], device atomic_uint &all [[buffer(2)]]) {\n"
"  uint k = uint(in.position.y) * 211 + uint(in.position.x); last[k] = last[k] * 5 + n; atomic_fetch_add_explicit(&all, 1, memory_order_relaxed); return in.color; }\n"
"struct Deep { float4 color [[color(0)]]; float z [[depth(any)]]; };\n"
"fragment Deep depths(Point in [[stage_in]]) { return {in.color, fract(in.position.x * 0.0371 + in.position.y * 0.0173)}; }\n"
"fragment float4 own_memory(Point in [[stage_in]]) { float4 a[4]; for (uint i = 0; i < 4; i++) a[i] = in.color * i; return a[uint(in.position.x) & 3]; }\n";

typedef struct { float at[2], size, turn, z, pad[3], color[4]; uint32_t points, rest[3]; } One;
static uint32_t seed;
static float next(void) { seed = seed * 1103515245 + 12345; return (float)(seed >> 16 & 0x7fff) / 32768; }

static const char *const names[] = {"plain", "holes", "reads", "writes", "depths", "own_memory"};
static id<MTLRenderPipelineState>
pipeline(int function, BOOL blends, NSUInteger samples)
{
    MTLRenderPipelineDescriptor *d = [[MTLRenderPipelineDescriptor alloc] init];
    d.vertexFunction = [library newFunctionWithName:@"corner"], d.fragmentFunction = [library newFunctionWithName:@(names[function])];
    d.rasterSampleCount = samples, d.supportIndirectCommandBuffers = function == 0;
    d.depthAttachmentPixelFormat = d.stencilAttachmentPixelFormat = MTLPixelFormatDepth32Float_Stencil8;
    MTLRenderPipelineColorAttachmentDescriptor *c = d.colorAttachments[0];
    c.pixelFormat = MTLPixelFormatRGBA8Unorm, c.blendingEnabled = blends;
    c.sourceRGBBlendFactor = MTLBlendFactorSourceAlpha, c.destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
    NSError *e = nil;
    id<MTLRenderPipelineState> p = [dev newRenderPipelineStateWithDescriptor:d error:&e];
    if (!p)
        printf("%s: %s\n", names[function], e.localizedDescription.UTF8String), exit(1);
    return p;
}
static id<MTLTexture>
target(MTLPixelFormat format, NSUInteger samples)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:W height:H mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    if (samples > 1)
        d.textureType = MTLTextureType2DMultisample, d.sampleCount = samples, d.storageMode = MTLStorageModePrivate;
    return [dev newTextureWithDescriptor:d];
}

/* What a pass leaves: colors, depths, stencils, counts and memory. */
static NSData *
picture(id<MTLCommandQueue> queue, uint32_t from, NSUInteger samples, int only, BOOL barriers)
{
    seed = from;
    id<MTLRenderPipelineState> all[6][2];
    for (int f = 0; f < 6; f++)
        for (int b = 0; b < 2; b++)
            all[f][b] = pipeline(f, b, samples);
    id<MTLDepthStencilState> tests[4];
    for (int i = 0; i < 4; i++) {
        MTLDepthStencilDescriptor *d = [[MTLDepthStencilDescriptor alloc] init];
        d.depthCompareFunction = i == 0 ? MTLCompareFunctionAlways : i == 1 ? MTLCompareFunctionGreater : MTLCompareFunctionLessEqual, d.depthWriteEnabled = i != 2;
        if (i == 3) {
            MTLStencilDescriptor *s = [[MTLStencilDescriptor alloc] init];
            s.stencilCompareFunction = MTLCompareFunctionNotEqual, s.depthStencilPassOperation = MTLStencilOperationIncrementWrap, s.depthFailureOperation = MTLStencilOperationInvert;
            d.frontFaceStencil = d.backFaceStencil = s;
        }
        tests[i] = [dev newDepthStencilStateWithDescriptor:d];
    }
    id<MTLTexture> color = target(MTLPixelFormatRGBA8Unorm, 1), many = samples > 1 ? target(MTLPixelFormatRGBA8Unorm, samples) : nil,
                   depth = target(MTLPixelFormatDepth32Float_Stencil8, samples), deep = samples > 1 ? target(MTLPixelFormatDepth32Float_Stencil8, 1) : depth;
    id<MTLBuffer> last = [dev newBufferWithLength:W * H * 4 options:0], counts = [dev newBufferWithLength:64 * 8 options:0], total = [dev newBufferWithLength:4 options:0],
                  out = [dev newBufferWithLength:W * H * 9 options:0], indices = [dev newBufferWithLength:64 * 2 options:0];
    for (int i = 0; i < 64; i++)
        ((uint16_t *)indices.contents)[i] = (uint16_t)(i * 7 % 13);
    MTLRenderPassDescriptor *d = [MTLRenderPassDescriptor renderPassDescriptor];
    d.colorAttachments[0].texture = many ?: color, d.colorAttachments[0].loadAction = MTLLoadActionClear, d.colorAttachments[0].storeAction = many ? MTLStoreActionMultisampleResolve : MTLStoreActionStore;
    d.colorAttachments[0].resolveTexture = many ? color : nil;
    d.depthAttachment.texture = d.stencilAttachment.texture = depth, d.depthAttachment.clearDepth = 0.5, d.stencilAttachment.clearStencil = 1;
    d.depthAttachment.loadAction = d.stencilAttachment.loadAction = MTLLoadActionClear;
    d.depthAttachment.storeAction = d.stencilAttachment.storeAction = many ? MTLStoreActionMultisampleResolve : MTLStoreActionStore;
    if (many)
        d.depthAttachment.resolveTexture = d.stencilAttachment.resolveTexture = deep;
    d.visibilityResultBuffer = counts;
    id<MTLCommandBuffer> b = [queue commandBuffer];
    id<MTLRenderCommandEncoder> e = [b renderCommandEncoderWithDescriptor:d];
    [e setFragmentBuffer:last offset:0 atIndex:0], [e setFragmentBuffer:total offset:0 atIndex:2];
    for (uint32_t i = 0; i < DRAWS; i++) {
        float kind = next();
        int f = only >= 0 ? only : kind < 0.4f ? 0 : kind < 0.55f ? 1 : kind < 0.65f ? 2 : kind < 0.7f ? 3 : kind < 0.85f ? 4 : 5;
        One o = {{next() * 2.2f - 1.1f, next() * 2.2f - 1.1f}, next() * next() * (i % 50 ? 0.5f : 3), next() * 6, next(), {0}, {next(), next(), next(), next()}, 0, {0}};
        [e setRenderPipelineState:all[f][next() < 0.5f]], [e setDepthStencilState:tests[(int)(next() * 4)]], [e setStencilReferenceValue:(uint32_t)(next() * 3)];
        [e setVertexBytes:&o length:sizeof o atIndex:0], [e setFragmentBytes:&i length:4 atIndex:1];
        [e setVisibilityResultMode:next() < 0.7f ? MTLVisibilityResultModeCounting : MTLVisibilityResultModeDisabled offset:8 * (NSUInteger)(next() * 64)];
        static const MTLPrimitiveType types[] = {MTLPrimitiveTypeTriangle, MTLPrimitiveTypeTriangleStrip, MTLPrimitiveTypeLine, MTLPrimitiveTypeLineStrip, MTLPrimitiveTypePoint};
        MTLPrimitiveType type = types[next() < 0.6f ? 0 : (int)(next() * 5)];
        NSUInteger count = 3 + (NSUInteger)(next() * 30), instances = next() < 0.8f ? 1 : 3;
        if (next() < 0.1f)
            [e setScissorRect:(MTLScissorRect){(NSUInteger)(next() * 50), (NSUInteger)(next() * 50), 100, 100}];
        else
            [e setScissorRect:(MTLScissorRect){0, 0, W, H}];
        if (next() < 0.5f)
            [e drawPrimitives:type vertexStart:0 vertexCount:count instanceCount:instances];
        else
            [e drawIndexedPrimitives:type indexCount:count indexType:MTLIndexTypeUInt16 indexBuffer:indices indexBufferOffset:0 instanceCount:instances];
        if (barriers)
            [e memoryBarrierWithScope:MTLBarrierScopeBuffers afterStages:MTLRenderStageFragment beforeStages:MTLRenderStageVertex];
    }
    [e endEncoding];
    id<MTLBlitCommandEncoder> c = [b blitCommandEncoder];
    MTLSize size = MTLSizeMake(W, H, 1);
    [c copyFromTexture:color sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:size toBuffer:out destinationOffset:0 destinationBytesPerRow:W * 4 destinationBytesPerImage:0];
    [c copyFromTexture:deep sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:size toBuffer:out destinationOffset:W * H * 4 destinationBytesPerRow:W * 4
        destinationBytesPerImage:0 options:MTLBlitOptionDepthFromDepthStencil];
    [c copyFromTexture:deep sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:size toBuffer:out destinationOffset:W * H * 8 destinationBytesPerRow:W
        destinationBytesPerImage:0 options:MTLBlitOptionStencilFromDepthStencil];
    [c endEncoding], [b commit], [b waitUntilCompleted];
    if (b.error)
        printf("%s\n", b.error.localizedDescription.UTF8String);
    NSMutableData *left = [NSMutableData dataWithBytes:out.contents length:out.length];
    [left appendBytes:last.contents length:last.length], [left appendBytes:counts.contents length:counts.length], [left appendBytes:total.contents length:4];
    return left;
}

int
main(void)
{
    @autoreleasepool {
        dev = TEST_DEVICE_FOR("draws");
        NSError *error = nil;
        if (!(library = [dev newLibraryWithSource:kSource options:nil error:&error]))
            return printf("%s\n", error.localizedDescription.UTF8String), 1;
        id<MTLCommandQueue> queue = [dev newCommandQueue];
        for (NSUInteger samples = 1; samples <= 4; samples += 3)
            for (int only = -1; only < 6; only++) {
                int differ = 0, empty = 0;
                for (uint32_t s = 0; s < 6; s++)
                    @autoreleasepool {
                        NSData *a = picture(queue, 77 + s * 1000, samples, only, YES), *b = picture(queue, 77 + s * 1000, samples, only, NO);
                        differ += ![a isEqual:b];
                        const uint32_t *px = a.bytes;
                        int drawn = 0;
                        for (int i = 0; i < W * H; i++)
                            drawn += px[i] != px[0];
                        empty += drawn < W * H / 4;
                    }
                printf("%lu samples, %s: %d of 6 passes differ%s\n", (unsigned long)samples, only < 0 ? "all kinds" : names[only], differ, empty ? ", and little is drawn" : "");
            }
    }
    return 0;
}
