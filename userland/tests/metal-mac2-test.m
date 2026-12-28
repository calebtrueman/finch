// SPDX-License-Identifier: MIT OR Apache-2.0
// What Mac2 has beyond Common3 that ANGLE, and with it WebGL, uses: outputs that function constants choose, passes that draw into nothing,
// barriers between draws, swizzled views, directions at a cube's edges, several outputs of one index, interpolants by template.
// On macOS's device and Finch's; the first line differs.
#import <Metal/Metal.h>
#import <dlfcn.h>

enum { Side = 16 };
static id<MTLDevice> dev;
static id<MTLCommandQueue> queue;
static id<MTLLibrary> shaders;

static NSString *const source =
    @"#include <metal_stdlib>\nusing namespace metal;\n"
     "constant bool first [[function_constant(0)]]; constant bool other = !first; constant int many [[function_constant(1)]]; constant bool deep = many > 2; constant bool masks = deep;\n"
     "struct V { float4 at [[position]]; float2 uv; float extra [[function_constant(first)]]; };\n"
     "vertex V corners(uint i [[vertex_id]]) { V v; float2 c = float2(i & 1, i >> 1) * 4 - 1; v.at = float4(c, 0.25, 1); v.uv = c * 0.5 + 0.5; if (first) v.extra = c.x; return v; }\n"
     "struct O { float4 a [[color(0), function_constant(first)]]; uint4 b [[color(0), function_constant(other)]]; float4 c [[color(1)]]; uint mask [[sample_mask, function_constant(masks)]]; float z [[depth(any), function_constant(other)]]; };\n"
     "fragment O chosen(V v [[stage_in]]) { O o; if (first) o.a = float4(v.uv, 0.5, 1); if (other) o.b = uint4(v.uv.x * 50, v.uv.y * 50, 7, many), o.z = v.uv.x; o.c = float4(1, v.uv, 0.25); if (many > 2) o.mask = uint(v.uv.x * 16); return o; }\n"
     "struct Z { float z [[depth(any)]]; uint s [[stencil]]; };\nfragment Z deepens(V v [[stage_in]]) { return {0.5, 3}; }\nstruct Y { uint s [[stencil]]; };\nfragment Y marks(V v [[stage_in]]) { return {3}; }\n"
     "fragment void counts(V v [[stage_in]], device atomic_uint *n [[buffer(0)]]) { atomic_fetch_add_explicit(n + uint(v.at.y), uint(v.at.x) + 1, memory_order_relaxed); }\n"
     "fragment void puts(V v [[stage_in]], texture2d<float, access::write> t [[texture(0)]]) { t.write(float4(v.uv, 3, 4), uint2(v.at.xy)); }\n"
     "fragment void mirrors(V v [[stage_in]], texture2d<float, access::read> t [[texture(0)]], texture2d<float, access::write> to [[texture(1)]], constant int &n [[buffer(0)]]) { uint2 q = uint2(v.at.xy); to.write(t.read(15 - q) * 0.5 + n, q); }\n"
     "struct I { float4 at [[position]]; interpolant<float2, interpolation::perspective> uv; };\n"
     "template <typename T, typename P> T aside(thread interpolant<T, P> &i, float2 by) { return i.interpolate_at_offset(by + 0.5); }\n"
     "fragment float4 between(I v [[stage_in]]) { return float4(aside(v.uv, float2(0.25, -0.25)), v.uv.interpolate_at_center()); }\n"
     "fragment float4 numbers(uint n [[primitive_id]], float4 at [[position]]) { return float4(n, at.xy, 1); }\n"
     "kernel void floats(device atomic_float *a [[buffer(0)]], device float *was [[buffer(1)]], uint i [[thread_position_in_grid]]) {\n"
     "    atomic_fetch_add_explicit(a + i % 4, float(i) * 0.5f, memory_order_relaxed); atomic_fetch_sub_explicit(a + 4 + i % 4, 0.25f, memory_order_relaxed); float e = 100; \n"
     "    if (i < 4) { was[i] = atomic_exchange_explicit(a + 8 + i, float(i) + 0.5f, memory_order_relaxed); while (!atomic_compare_exchange_weak_explicit(a + 12 + i, &e, e * 2, memory_order_relaxed, memory_order_relaxed)); was[4 + i] = e; } }\n"
     "kernel void sides(texturecube<float, access::read_write> t [[texture(0)]], texturecube_array<float, access::write> to [[texture(1)]], uint3 i [[thread_position_in_grid]]) {\n"
     "    float4 v = t.read(i.xy, i.z); t.write(v * 2 + 1, i.xy, i.z); t.fence(); to.write(t.read(i.xy, i.z) + float4(t.get_width(), to.get_array_size(), 0, 0), i.xy, i.z, 1); }\n"
     "kernel void looks(texturecube<float> t [[texture(0)]], texture2d<float> s [[texture(1)]], device float4 *o [[buffer(0)]], uint i [[thread_position_in_grid]]) {\n"
     "    constexpr sampler n(filter::nearest), l(filter::linear); const float d[] = {0.703125, 0.7, 0.701}; float3 q = float3(d[i / 8 % 3], d[i / 24 % 3], d[i / 72 % 3]) * select(float3(1), float3(-1), bool3(i & 1, i & 2, i & 4));\n"
     "    o[i * 3] = t.sample(n, q, level(0)); o[i * 3 + 1] = t.sample(l, q, level(0)); o[i * 3 + 2] = s.read(uint2(i % 16, i / 16 % 16)) + s.gather(n, float2(i % 16, i / 16 % 16) / 16, int2(0), component::y); }\n";

static id<MTLTexture>
texture(MTLPixelFormat format, NSUInteger samples, MTLTextureUsage usage)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:Side height:Side mipmapped:NO];
    d.textureType = samples > 1 ? MTLTextureType2DMultisample : MTLTextureType2D, d.sampleCount = samples, d.usage = usage;
    d.storageMode = samples > 1 || format == MTLPixelFormatDepth32Float ? MTLStorageModePrivate : MTLStorageModeShared;
    return [dev newTextureWithDescriptor:d];
}
static id<MTLRenderPipelineState>
pipeline(NSString *name, BOOL first, int many, NSUInteger samples, MTLPixelFormat color, MTLPixelFormat second, MTLPixelFormat depth)
{
    MTLFunctionConstantValues *v = [MTLFunctionConstantValues new];
    [v setConstantValue:&first type:MTLDataTypeBool atIndex:0], [v setConstantValue:&many type:MTLDataTypeInt atIndex:1];
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    NSError *error = nil;
    d.vertexFunction = [shaders newFunctionWithName:@"corners" constantValues:v error:&error], d.fragmentFunction = [shaders newFunctionWithName:name constantValues:v error:&error];
    d.rasterSampleCount = samples, d.colorAttachments[0].pixelFormat = color, d.colorAttachments[1].pixelFormat = second, d.depthAttachmentPixelFormat = depth;
    id<MTLRenderPipelineState> s = [dev newRenderPipelineStateWithDescriptor:d error:&error];
    if (!s) printf("no pipeline %s: %s\n", name.UTF8String, error.localizedDescription.UTF8String);
    return s;
}
static void
run(void (^with)(id<MTLCommandBuffer>))
{
    id<MTLCommandBuffer> c = [queue commandBuffer];
    with(c);
    [c commit], [c waitUntilCompleted];
    if (c.status != MTLCommandBufferStatusCompleted) printf("status %ld: %s\n", (long)c.status, c.error.localizedDescription.UTF8String);
}
static void
show(const char *what, id<MTLTexture> t, BOOL whole)
{
    static float v[Side * Side * 4];
    [t getBytes:v bytesPerRow:Side * 16 fromRegion:MTLRegionMake2D(0, 0, Side, Side) mipmapLevel:0];
    printf("%s", what);
    for (int i = 0; i < Side * Side * 4; i++) {
        printf("%s", i % 64 ? " " : "\n  ");
        if (whole) printf("%d", ((int *)v)[i]);
        else printf("%.5g", v[i]);
    }
    printf("\n");
}

static void
outputs(void)
{
    puts("--- outputs by constants");
    for (int k = 0; k < 8; k++) {
        BOOL first = k & 1, depth = k & 4;
        int many = k & 2 ? 4 : 1;
        NSUInteger samples = (NSUInteger)many;
        MTLPixelFormat f = first ? MTLPixelFormatRGBA32Float : MTLPixelFormatRGBA32Uint, z = depth ? MTLPixelFormatDepth32Float : MTLPixelFormatInvalid;
        id<MTLRenderPipelineState> p = pipeline(@"chosen", first, many, samples, f, MTLPixelFormatRGBA32Float, z);
        if (!p) continue;
        MTLTextureUsage used = MTLTextureUsageRenderTarget;
        id<MTLTexture> a = texture(f, samples, used), b = texture(MTLPixelFormatRGBA32Float, samples, used), r = texture(MTLPixelFormatRGBA32Float, 1, used), d = texture(MTLPixelFormatDepth32Float, samples, used);
        id<MTLBuffer> o = [dev newBufferWithLength:Side * Side * 4 options:0];
        run(^(id<MTLCommandBuffer> c) {
            MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor new];
            pass.colorAttachments[0].texture = a, pass.colorAttachments[0].loadAction = MTLLoadActionClear, pass.colorAttachments[0].storeAction = MTLStoreActionStore;
            pass.colorAttachments[1].texture = b, pass.colorAttachments[1].loadAction = MTLLoadActionClear, pass.colorAttachments[1].storeAction = samples > 1 ? MTLStoreActionMultisampleResolve : MTLStoreActionStore;
            if (samples > 1) pass.colorAttachments[1].resolveTexture = r;
            if (depth) pass.depthAttachment.texture = d, pass.depthAttachment.loadAction = MTLLoadActionClear, pass.depthAttachment.storeAction = MTLStoreActionStore;
            id<MTLRenderCommandEncoder> e = [c renderCommandEncoderWithDescriptor:pass];
            MTLDepthStencilDescriptor *s = [MTLDepthStencilDescriptor new];
            s.depthWriteEnabled = YES, s.depthCompareFunction = MTLCompareFunctionLess;
            [e setRenderPipelineState:p];
            if (depth) [e setDepthStencilState:[dev newDepthStencilStateWithDescriptor:s]];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3], [e endEncoding];
            if (depth && samples == 1) {
                id<MTLBlitCommandEncoder> t = [c blitCommandEncoder];
                [t copyFromTexture:d sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(Side, Side, 1) toBuffer:o destinationOffset:0 destinationBytesPerRow:Side * 4 destinationBytesPerImage:Side * Side * 4], [t endEncoding];
            }
        });
        printf("%d of %d, depth %d", first, many, depth);
        if (samples == 1) show("", a, !first);
        show(" second", samples > 1 ? r : b, NO);
        if (depth && samples == 1) for (int i = 0; i < Side * Side; i += 5) printf(" %g", ((float *)o.contents)[i]);
        printf("\n");
    }
}

static void
passes(void)
{
    puts("--- formats that aren't there");
    pipeline(@"deepens", NO, 1, 1, MTLPixelFormatRGBA8Unorm, 0, 0), pipeline(@"deepens", NO, 1, 1, MTLPixelFormatRGBA8Unorm, 0, MTLPixelFormatDepth32Float), pipeline(@"marks", NO, 1, 1, MTLPixelFormatRGBA8Unorm, 0, MTLPixelFormatDepth32Float);
    puts("--- passes without targets, barriers");
    for (NSUInteger samples = 1; samples <= 4; samples += 3) {
        id<MTLRenderPipelineState> p = pipeline(@"counts", NO, 1, samples, 0, 0, 0);
        id<MTLBuffer> n = [dev newBufferWithLength:64 * 4 options:0];
        run(^(id<MTLCommandBuffer> c) {
            MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor new];
            pass.renderTargetWidth = 13, pass.renderTargetHeight = 11, pass.defaultRasterSampleCount = samples;
            id<MTLRenderCommandEncoder> e = [c renderCommandEncoderWithDescriptor:pass];
            [e setRenderPipelineState:p], [e setFragmentBuffer:n offset:0 atIndex:0], [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3], [e endEncoding];
        });
        // (the M4 does an atomic once for each sample)
        for (int i = 0; i < 16; i++) printf(" %d", ((uint32_t *)n.contents)[i] != 0 && samples > 1 ? 1 : ((uint32_t *)n.contents)[i]);
        printf("\n");
    }
    // Each draw reads what the one before wrote. (Of Apple's GPUs only those before Apple3 take barriers after the fragment stage: fences do it here.)
    MTLTextureUsage used = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    NSArray<id<MTLTexture>> *t = @[texture(MTLPixelFormatRGBA32Float, 1, used), texture(MTLPixelFormatRGBA32Float, 1, used)];
    id<MTLRenderPipelineState> lays = pipeline(@"puts", NO, 1, 1, 0, 0, 0), mirrors = pipeline(@"mirrors", NO, 1, 1, 0, 0, 0);
    run(^(id<MTLCommandBuffer> c) {
        id<MTLFence> f = [dev newFence];
        for (int i = 0; i < 6; i++) {
            MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor new];
            pass.renderTargetWidth = pass.renderTargetHeight = Side, pass.defaultRasterSampleCount = 1;
            id<MTLRenderCommandEncoder> e = [c renderCommandEncoderWithDescriptor:pass];
            if (i) [e waitForFence:f beforeStages:MTLRenderStageFragment];
            [e setRenderPipelineState:i ? mirrors : lays], [e setFragmentTexture:t[(i + 1) & 1] atIndex:i ? 0 : 1], [e setFragmentTexture:t[i & 1] atIndex:i ? 1 : 0], [e setFragmentBytes:&i length:4 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3], [e updateFence:f afterStages:MTLRenderStageFragment], [e endEncoding];
        }
    });
    show("there and back", t[1], NO);
}

static void
looks(void)
{
    puts("--- cubes, views, interpolants");
    id<MTLTexture> cube = [dev newTextureWithDescriptor:[MTLTextureDescriptor textureCubeDescriptorWithPixelFormat:MTLPixelFormatRGBA32Float size:4 mipmapped:NO]];
    for (NSUInteger f = 0; f < 6; f++) {
        float v[64];
        for (int i = 0; i < 16; i++) v[i * 4] = f, v[i * 4 + 1] = i % 4, v[i * 4 + 2] = i / 4, v[i * 4 + 3] = (float)(f * 16) + i;
        [cube replaceRegion:MTLRegionMake2D(0, 0, 4, 4) mipmapLevel:0 slice:f withBytes:v bytesPerRow:64 bytesPerImage:256];
    }
    id<MTLTexture> plain = texture(MTLPixelFormatRGBA8Unorm, 1, MTLTextureUsageShaderRead | MTLTextureUsagePixelFormatView);
    uint8_t bytes[Side * Side * 4];
    for (int i = 0; i < Side * Side * 4; i++) bytes[i] = (uint8_t)(i * 37);
    [plain replaceRegion:MTLRegionMake2D(0, 0, Side, Side) mipmapLevel:0 withBytes:bytes bytesPerRow:Side * 4];
    NSError *error = nil;
    id<MTLComputePipelineState> k = [dev newComputePipelineStateWithFunction:[shaders newFunctionWithName:@"looks"] error:&error];
    for (int w = 0; w < 4; w++) {
        const MTLTextureSwizzleChannels as[] = {{2, 3, 4, 5}, {MTLTextureSwizzleBlue, MTLTextureSwizzleGreen, MTLTextureSwizzleRed, MTLTextureSwizzleOne}, {MTLTextureSwizzleRed, MTLTextureSwizzleRed, MTLTextureSwizzleRed, MTLTextureSwizzleGreen}, {MTLTextureSwizzleZero, MTLTextureSwizzleOne, MTLTextureSwizzleAlpha, MTLTextureSwizzleZero}};
        id<MTLTexture> view = [plain newTextureViewWithPixelFormat:MTLPixelFormatRGBA8Unorm textureType:MTLTextureType2D levels:NSMakeRange(0, 1) slices:NSMakeRange(0, 1) swizzle:as[w]];
        id<MTLBuffer> o = [dev newBufferWithLength:216 * 48 options:0];
        run(^(id<MTLCommandBuffer> c) {
            id<MTLComputeCommandEncoder> e = [c computeCommandEncoder];
            [e setComputePipelineState:k], [e setTexture:cube atIndex:0], [e setTexture:view atIndex:1], [e setBuffer:o offset:0 atIndex:0], [e dispatchThreads:MTLSizeMake(216, 1, 1) threadsPerThreadgroup:MTLSizeMake(32, 1, 1)], [e endEncoding];
        });
        const float *v = o.contents;
        for (int i = w ? 2 : 0; i < 648; i += w ? 3 : 1) printf("%s%.4f %.4f %.4f %.4f", i % 3 ? " | " : "\n  ", v[i * 4], v[i * 4 + 1], v[i * 4 + 2], v[i * 4 + 3]);
        printf("\n");
    }
    id<MTLTexture> to = texture(MTLPixelFormatRGBA32Float, 1, MTLTextureUsageRenderTarget);
    run(^(id<MTLCommandBuffer> c) {
        MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor new];
        pass.colorAttachments[0].texture = to, pass.colorAttachments[0].loadAction = MTLLoadActionClear, pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        id<MTLRenderCommandEncoder> e = [c renderCommandEncoderWithDescriptor:pass];
        [e setRenderPipelineState:pipeline(@"between", NO, 1, 1, MTLPixelFormatRGBA32Float, 0, 0)], [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3], [e endEncoding];
    });
    show("interpolants", to, NO);
}

static void
stores(void)
{
    puts("--- float atomics, cubes written, numbers of triangles");
    NSError *error = nil;
    id<MTLComputePipelineState> floats = [dev newComputePipelineStateWithFunction:[shaders newFunctionWithName:@"floats"] error:&error], sides = [dev newComputePipelineStateWithFunction:[shaders newFunctionWithName:@"sides"] error:&error];
    if (!floats || !sides) {
        printf("no pipeline: %s\n", error.localizedDescription.UTF8String);
        return;
    }
    id<MTLBuffer> a = [dev newBufferWithLength:64 options:0], was = [dev newBufferWithLength:32 options:0];
    for (int i = 0; i < 16; i++) ((float *)a.contents)[i] = (float)i;
    MTLTextureDescriptor *d = [MTLTextureDescriptor textureCubeDescriptorWithPixelFormat:MTLPixelFormatRGBA32Float size:4 mipmapped:NO];
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    id<MTLTexture> cube = [dev newTextureWithDescriptor:d];
    d.textureType = MTLTextureTypeCubeArray, d.arrayLength = 2;
    id<MTLTexture> cubes = [dev newTextureWithDescriptor:d];
    float v[64];
    for (NSUInteger f = 0; f < 6; f++) {
        for (int i = 0; i < 64; i++) v[i] = (float)(f * 64) + i;
        [cube replaceRegion:MTLRegionMake2D(0, 0, 4, 4) mipmapLevel:0 slice:f withBytes:v bytesPerRow:64 bytesPerImage:256];
    }
    id<MTLTexture> to = texture(MTLPixelFormatRGBA32Float, 1, MTLTextureUsageRenderTarget);
    run(^(id<MTLCommandBuffer> c) {
        id<MTLComputeCommandEncoder> e = [c computeCommandEncoder];
        [e setComputePipelineState:floats], [e setBuffer:a offset:0 atIndex:0], [e setBuffer:was offset:0 atIndex:1], [e dispatchThreads:MTLSizeMake(256, 1, 1) threadsPerThreadgroup:MTLSizeMake(32, 1, 1)];
        [e setComputePipelineState:sides], [e setTexture:cube atIndex:0], [e setTexture:cubes atIndex:1], [e dispatchThreads:MTLSizeMake(4, 4, 6) threadsPerThreadgroup:MTLSizeMake(4, 4, 1)], [e endEncoding];
        MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor new];
        pass.colorAttachments[0].texture = to, pass.colorAttachments[0].loadAction = MTLLoadActionClear, pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        id<MTLRenderCommandEncoder> r = [c renderCommandEncoderWithDescriptor:pass];
        [r setRenderPipelineState:pipeline(@"numbers", NO, 1, 1, MTLPixelFormatRGBA32Float, 0, 0)];
        for (NSUInteger i = 0; i < 4; i++) [r setScissorRect:(MTLScissorRect){i * 4, 0, 4, Side}], [r drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3 instanceCount:i + 1];
        [r endEncoding];
    });
    for (int i = 0; i < 16; i++) printf(" %g", ((float *)a.contents)[i]);
    for (int i = 0; i < 8; i++) printf(" %g", ((float *)was.contents)[i]);
    printf("\n");
    for (NSUInteger f = 0; f < 6; f++) {
        [cubes getBytes:v bytesPerRow:64 bytesPerImage:256 fromRegion:MTLRegionMake2D(0, 0, 4, 4) mipmapLevel:0 slice:6 + f];
        for (int i = 0; i < 64; i++) printf(" %g", v[i]);
        printf("\n");
    }
    show("numbers", to, NO);
}

static void
barriers(void)
{
    // Dispatches that may run at once, each of which reads what the one before wrote.
    puts("--- barriers between dispatches");
    NSError *error = nil;
    id<MTLComputePipelineState> twice = [dev newComputePipelineStateWithFunction:[shaders newFunctionWithName:@"floats"] error:&error];
    id<MTLBuffer> a = [dev newBufferWithLength:64 options:0], was = [dev newBufferWithLength:32 options:0];
    run(^(id<MTLCommandBuffer> c) {
        id<MTLComputeCommandEncoder> e = [c computeCommandEncoderWithDispatchType:MTLDispatchTypeConcurrent];
        [e setComputePipelineState:twice], [e setBuffer:a offset:0 atIndex:0], [e setBuffer:was offset:0 atIndex:1];
        for (int i = 0; i < 5; i++) {
            [e dispatchThreads:MTLSizeMake(64, 1, 1) threadsPerThreadgroup:MTLSizeMake(32, 1, 1)];
            if (i & 1) [e memoryBarrierWithScope:MTLBarrierScopeBuffers];
            else [e memoryBarrierWithResources:(id<MTLResource>[]){a, was} count:2];
        }
        [e endEncoding];
    });
    for (int i = 0; i < 16; i++) printf(" %g", ((float *)a.contents)[i]);
    for (int i = 0; i < 8; i++) printf(" %g", ((float *)was.contents)[i]);
    printf("\n");
}

int
main(void)
{
    @autoreleasepool {
        setenv("FINCH_METAL_SOFTWARE", "1", 1);
        dev = MTLCreateSystemDefaultDevice();
        Dl_info where = {};
        dladdr((void *)MTLCreateSystemDefaultDevice, &where);
        printf("%s %s\n", dev.name.UTF8String, where.dli_fname);
        queue = [dev newCommandQueue];
        NSError *error = nil;
        shaders = [dev newLibraryWithSource:source options:nil error:&error];
        if (!shaders) {
            printf("no library: %s\n", error.localizedDescription.UTF8String);
            return 1;
        }
        outputs(), passes(), looks(), stores(), barriers();
    }
    return 0;
}
