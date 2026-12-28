// SPDX-License-Identifier: MIT OR Apache-2.0
// What Apple's feature table lists for the family Common3 and no other test looks at: raster order groups, layers of
// multisample textures, depth and stencil resolved by filter, stencil values from fragment functions, textures read and
// written by every kind of function, what quads share, threadgroups of uneven sizes. (docs/design/METAL.md says which test
// has the rest.) On macOS's device and Finch's; the first line differs.
#import <Metal/Metal.h>
#import <dlfcn.h>

enum { Side = 16, Layers = 3 };
static id<MTLDevice> dev;
static id<MTLCommandQueue> queue;
static id<MTLLibrary> shaders;

static NSString *const source =
    @"#include <metal_stdlib>\nusing namespace metal;\n"
     "struct V { float4 at [[position]]; float2 uv; uint n [[flat]]; };\n"
     "struct L { float4 at [[position]]; float2 uv; uint n [[flat]]; uint layer [[render_target_array_index]]; };\n"
     // Triangles that lie over each other in many ways: everyone's place depends on its number. (All within the picture: of what is
     // cut at its edge, the M4 may run the function twice for a pixel that both pieces share. And only pixels covered whole count:
     // of two that have no sample in common it keeps no order.)
     "V lie(uint i, uint n) { V v; float2 c = float2(i & 1, i >> 1) * 2 - 1; const float2 turns[] = {{8, 3}, {5, -7}, {-6, 5}, {2, 9}, {-7, -4}, {7, 1}, {-1, 6}}; float2 a = turns[n % 7] / 8; float2x2 turn = float2x2(a.x, a.y, -a.y, a.x);\n"
     "    v.at = float4(turn * c * (0.5 + float(n % 5) * 0.125) * 0.4375 + float2(n % 3, n % 4) * 0.125 - 0.125, float(n * 7 % 32) / 32, 1); v.uv = c; v.n = n; return v; }\n"
     "vertex V heap(uint i [[vertex_id]], uint n [[instance_id]]) { return lie(i, n); }\n"
     "vertex L stack(uint i [[vertex_id]], uint n [[instance_id]]) { V v = lie(i, n); return {v.at, v.uv, n, n % 3}; }\n"
     "struct Held { device uint *b [[id(0), raster_order_group(0)]]; texture2d<uint, access::read_write> t [[id(1), raster_order_group(1)]]; };\n"
     "fragment void buffers(V v [[stage_in]], device uint *b [[buffer(0), raster_order_group(0)]], uint m [[sample_mask]]) { if (popcount(m) != get_num_samples()) return; uint2 q = uint2(v.at.xy); uint k = q.y * 16 + q.x; b[k] = b[k] * 31 + v.n + 1; }\n"
     "fragment void textures(V v [[stage_in]], texture2d<uint, access::read_write> t [[texture(0), raster_order_group(0)]], uint m [[sample_mask]]) { if (popcount(m) != get_num_samples()) return; uint2 q = uint2(v.at.xy); t.write(t.read(q) * 31 + v.n + 1, q); }\n"
     "fragment void held(V v [[stage_in]], constant Held &h [[buffer(0)]]) { uint2 q = uint2(v.at.xy); uint k = q.y * 16 + q.x; uint was = h.b[k]; h.b[k] = was * 31 + v.n + 1; h.t.write(h.t.read(q) * 31 + was + v.n, q); }\n"
     "fragment void two(V v [[stage_in]], device uint *a [[buffer(0), raster_order_group(0)]], texture2d<uint, access::read_write> t [[texture(0), raster_order_group(1)]]) {\n"
     "    uint2 q = uint2(v.at.xy); uint k = q.y * 16 + q.x; uint was = a[k]; a[k] = was * 5 + v.n; t.write(t.read(q) * 3 + was, q); }\n"
     "fragment void masks(V v [[stage_in]], uint i [[sample_id]], uint m [[sample_mask]], device atomic_uint *b [[buffer(0)]]) { uint2 q = uint2(v.at.xy); atomic_fetch_or_explicit(&b[q.y * 16 + q.x], m << (i * 8), memory_order_relaxed); }\n"
     "struct Pixel { float4 c [[color(0), raster_order_group(0)]]; };\n"
     "fragment Pixel colors(V v [[stage_in]], Pixel was, device uint *b [[buffer(0), raster_order_group(0)]], uint m [[sample_mask]]) { if (popcount(m) != get_num_samples()) return was; uint2 q = uint2(v.at.xy); uint k = q.y * 16 + q.x; b[k] = b[k] * 7 + uint(was.c.x * 255); return {fract(was.c * 0.5 + float4(v.n % 7, v.n % 3, v.n, 1) / 8)}; }\n"
     // Layers with samples.
     "struct Out { float4 c [[color(0)]]; };\n"
     "fragment Out plain(L v [[stage_in]]) { return {float4(v.uv, v.n, v.layer)}; }\n"
     "struct Sides { float4 c [[color(0)]]; uint s [[stencil]]; };\n"
     "fragment Sides stencils(V v [[stage_in]]) { return {float4(v.n), v.n * 5 + uint(v.at.x)}; }\n"
     "struct Alone { uint s [[stencil]]; float d [[depth(any)]]; };\n"
     "fragment Alone both(V v [[stage_in]], uint i [[sample_id]]) { return {v.n * 9 + i, fract(v.n * 0.37 + i * 0.21)}; }\n"
     "kernel void samples(texture2d_ms_array<float> t [[texture(0)]], depth2d_ms_array<float> d [[texture(1)]], device float4 *o [[buffer(0)]], uint3 at [[thread_position_in_grid]]) {\n"
     "    uint k = ((at.z * 16 + at.y) * 16 + at.x); uint s = at.x % 4; o[k] = t.read(at.xy, at.z, s) + d.read(at.xy, at.z, (s + 1) % 4) * 100; if (k == 0) o[768] = float4(t.get_width(), t.get_array_size(), t.get_num_samples(), d.get_array_size()); }\n"
     // Textures read and written.
     "vertex V writes(uint i [[vertex_id]], uint n [[instance_id]], texture2d<float, access::read_write> t [[texture(0)]]) { uint2 q(n, i); t.write(t.read(q) * 2 + float4(i, n, 0, 1), q); V v; v.at = float4(float2(i & 1, i >> 1) * 4 - 1, 0.5, 1); v.uv = 0; v.n = n; return v; }\n"
     "fragment float4 rewrites(V v [[stage_in]], texture2d_array<float, access::read_write> a [[texture(0)]], texture3d<int, access::read_write> b [[texture(1)]], texture1d<float, access::read_write> c [[texture(2)]]) {\n"
     "    uint2 q = uint2(v.at.xy); float4 was = a.read(q, 1); a.write(was + float4(q.x, q.y, 1, 2), q, 1); a.fence(); float4 now = a.read(q, 1); b.write(b.read(uint3(q, q.x % 2)) - int4(q.x), uint3(q, q.x % 2)); if (q.y == 0) c.write(c.read(q.x) * 3, q.x); return now; }\n"
     "kernel void again(texture2d<half, access::read_write> t [[texture(0)]], uint2 at [[thread_position_in_grid]]) { for (int i = 0; i < 3; i++) { t.write(t.read(at) * 2 + half(at.x), at); t.fence(); } }\n"
     // Quads.
     // (macOS's compiler gives a half's bits as a number where one that was turned round is made a float: not asked here)
     "#define HALF(x) (is_same_v<T, half> ? T(0) : x)\n"
     "template <typename T> void shares(device float *o, T x, ushort l) {\n"
     "    T v[] = {quad_broadcast(x, 1), quad_broadcast_first(x), quad_shuffle(x, (l + 3) % 4), quad_shuffle_xor(x, 2), HALF(quad_shuffle_rotate_up(x, 1)), HALF(quad_shuffle_rotate_down(x, 1)), HALF(quad_shuffle_and_fill_up(x, T(9), 1)), HALF(quad_shuffle_and_fill_down(x, T(9), 1)),\n"
     "        quad_sum(x), quad_product(x), quad_min(x), quad_max(x), quad_prefix_exclusive_sum(x), quad_prefix_inclusive_sum(x), quad_prefix_exclusive_product(x), quad_prefix_inclusive_product(x),\n"
     "        T(quad_any(x > T(5))), T(quad_all(x > T(1))), T(quad_is_first()), T(uint(quad_vote::vote_t(quad_active_threads_mask()) & 15)), T(uint(quad_vote::vote_t(quad_ballot(x > T(4))) & 15))};\n"
     "    for (int i = 0; i < 21; i++) o[i] = float(v[i]); }\n"
     "kernel void quads(device float *o [[buffer(0)]], uint i [[thread_position_in_grid]], ushort l [[thread_index_in_quadgroup]], ushort g [[quadgroup_index_in_threadgroup]], ushort n [[quadgroups_per_threadgroup]]) {\n"
     "    shares(o + i * 90, int(i * 5 % 11), l); shares(o + i * 90 + 21, float(i * 7 % 13) + 0.5f, l); shares(o + i * 90 + 42, half(i % 9), l); shares(o + i * 90 + 63, ushort(i * 3 % 8), l); o[i * 90 + 84] = l; o[i * 90 + 85] = g; o[i * 90 + 86] = n;\n"
     "    if (i % 4 != 2) o[i * 90 + 87] = quad_sum(int(i)), o[i * 90 + 88] = uint(quad_vote::vote_t(quad_active_threads_mask())); o[i * 90 + 89] = quad_and(i) + quad_or(i) + quad_xor(i); }\n"
     "fragment float4 beside(V v [[stage_in]]) { float x = floor(v.at.x) + floor(v.at.y) * 16; return float4(quad_shuffle(x, 3) - x, quad_sum(x), quad_broadcast(x, 0), quad_max(x)); }\n"
     // Threadgroups of uneven sizes.
     "kernel void uneven(device uint *o [[buffer(0)]], uint3 at [[thread_position_in_grid]], uint3 all [[threads_per_grid]], uint3 mine [[threads_per_threadgroup]], uint3 asked [[dispatch_threads_per_threadgroup]], uint3 group [[threadgroup_position_in_grid]],\n"
     "    uint3 groups [[threadgroups_per_grid]], uint in [[thread_index_in_threadgroup]], uint3 inside [[thread_position_in_threadgroup]], uint simds [[simdgroups_per_threadgroup]], uint most [[dispatch_simdgroups_per_threadgroup]], threadgroup atomic_uint &sum [[threadgroup(0)]]) {\n"
     "    if (in == 0) atomic_store_explicit(&sum, 0, memory_order_relaxed); threadgroup_barrier(mem_flags::mem_threadgroup); atomic_fetch_add_explicit(&sum, at.x + 1, memory_order_relaxed); threadgroup_barrier(mem_flags::mem_threadgroup);\n"
     "    device uint *p = o + ((at.z * all.y + at.y) * all.x + at.x) * 8; p[0] = mine.x * 10000 + mine.y * 100 + mine.z; p[1] = asked.x * 10000 + asked.y * 100 + asked.z; p[2] = group.x * 10000 + group.y * 100 + group.z;\n"
     "    p[3] = groups.x * 10000 + groups.y * 100 + groups.z; p[4] = in; p[5] = inside.x * 10000 + inside.y * 100 + inside.z; p[6] = simds * 100 + most; p[7] = atomic_load_explicit(&sum, memory_order_relaxed); }\n";

static unsigned
sum(const void *p, size_t n)
{
    unsigned h = 2166136261u;
    for (size_t i = 0; i < n; i++) h = (h ^ ((const uint8_t *)p)[i]) * 16777619u;
    return h;
}
static id<MTLComputePipelineState>
kernel(NSString *name)
{
    NSError *error = nil;
    id<MTLComputePipelineState> s = [dev newComputePipelineStateWithFunction:[shaders newFunctionWithName:name] error:&error];
    if (!s) printf("no pipeline %s: %s\n", name.UTF8String, error.localizedDescription.UTF8String);
    return s;
}
static id<MTLRenderPipelineState>
pipeline(NSString *vertex, NSString *fragment, NSUInteger samples, MTLPixelFormat color, MTLPixelFormat depth)
{
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [shaders newFunctionWithName:vertex], d.fragmentFunction = fragment ? [shaders newFunctionWithName:fragment] : nil;
    d.colorAttachments[0].pixelFormat = color, d.rasterSampleCount = samples, d.inputPrimitiveTopology = MTLPrimitiveTopologyClassTriangle;
    if (depth != MTLPixelFormatStencil8) d.depthAttachmentPixelFormat = depth;
    if (depth == MTLPixelFormatDepth32Float_Stencil8 || depth == MTLPixelFormatStencil8) d.stencilAttachmentPixelFormat = depth;
    NSError *error = nil;
    id<MTLRenderPipelineState> s = [dev newRenderPipelineStateWithDescriptor:d error:&error];
    if (!s) printf("no pipeline %s, %s: %s\n", vertex.UTF8String, fragment.UTF8String, error.localizedDescription.UTF8String);
    return s;
}
static id<MTLTexture>
texture(MTLTextureType type, MTLPixelFormat format, NSUInteger samples, NSUInteger layers, MTLTextureUsage usage)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor new];
    d.textureType = type, d.pixelFormat = format, d.width = Side, d.height = type == MTLTextureType1D ? 1 : Side, d.sampleCount = samples, d.usage = usage;
    if (type == MTLTextureType3D) d.depth = layers; else d.arrayLength = layers;
    BOOL kept = samples > 1 || format >= MTLPixelFormatDepth16Unorm;
    d.storageMode = kept ? MTLStorageModePrivate : MTLStorageModeShared;
    id<MTLTexture> t = [dev newTextureWithDescriptor:d];
    if (!kept) {
        static const uint8_t nothing[Side * Side * 16];
        for (NSUInteger i = 0; i < (type == MTLTextureType3D ? 1 : layers); i++)
            [t replaceRegion:MTLRegionMake3D(0, 0, 0, Side, d.height, d.depth > 1 ? 1 : 1) mipmapLevel:0 slice:i withBytes:nothing bytesPerRow:type == MTLTextureType1D ? 0 : Side * 16 bytesPerImage:type == MTLTextureType3D ? Side * Side * 16 : 0];
        if (type == MTLTextureType3D)
            for (NSUInteger z = 1; z < layers; z++) [t replaceRegion:MTLRegionMake3D(0, 0, z, Side, Side, 1) mipmapLevel:0 slice:0 withBytes:nothing bytesPerRow:Side * 16 bytesPerImage:Side * Side * 16];
    }
    return t;
}
static id<MTLBuffer> room(size_t n) { return [dev newBufferWithLength:n options:0]; }

static void
run(void (^with)(id<MTLCommandBuffer>))
{
    id<MTLCommandBuffer> c = [queue commandBuffer];
    with(c);
    [c commit], [c waitUntilCompleted];
    if (c.status != MTLCommandBufferStatusCompleted) printf("status %ld: %s\n", (long)c.status, c.error.localizedDescription.UTF8String);
}
static void
numbers(const uint32_t *v, int count, int each)
{
    for (int i = 0; i < count; i++) printf("%s%x", i % each ? " " : "\n ", v[i]);
    printf("\n");
}

/* --- raster order groups --- */

static void
orders(void)
{
    printf("raster order groups: %d %d\n", dev.areRasterOrderGroupsSupported, dev.rasterOrderGroupsSupported);
    MTLTextureUsage used = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    for (NSString *name in @[@"buffers", @"textures", @"held", @"two", @"colors", @"masks"])
        for (int samples = 1; samples <= 4; samples += 3) {
            // (what has two groups and asks for its coverage, the M4 runs once a sample)
            if (samples > 1 && ([name isEqual:@"held"] || [name isEqual:@"two"])) continue;
            id<MTLRenderPipelineState> p = pipeline(@"heap", name, (NSUInteger)samples, MTLPixelFormatRGBA8Unorm, MTLPixelFormatInvalid);
            if (!p) continue;
            id<MTLBuffer> b = room(Side * Side * 4);
            id<MTLTexture> t = texture(MTLTextureType2D, MTLPixelFormatR32Uint, 1, 1, used), to = texture(samples > 1 ? MTLTextureType2DMultisample : MTLTextureType2D, MTLPixelFormatRGBA8Unorm, (NSUInteger)samples, 1, MTLTextureUsageRenderTarget);
            id<MTLBuffer> held = nil;
            if ([name isEqual:@"held"]) {
                id<MTLArgumentEncoder> a = [[shaders newFunctionWithName:@"held"] newArgumentEncoderWithBufferIndex:0];
                held = room(a.encodedLength), [a setArgumentBuffer:held offset:0], [a setBuffer:b offset:0 atIndex:0], [a setTexture:t atIndex:1];
            }
            run(^(id<MTLCommandBuffer> c) {
                MTLRenderPassDescriptor *d = [MTLRenderPassDescriptor new];
                d.colorAttachments[0].texture = to, d.colorAttachments[0].loadAction = MTLLoadActionClear, d.colorAttachments[0].storeAction = MTLStoreActionStore;
                id<MTLRenderCommandEncoder> e = [c renderCommandEncoderWithDescriptor:d];
                [e setRenderPipelineState:p], [e setFragmentBuffer:held ?: b offset:0 atIndex:0], [e setFragmentTexture:t atIndex:0];
                if (held) [e useResource:b usage:MTLResourceUsageRead | MTLResourceUsageWrite stages:MTLRenderStageFragment], [e useResource:t usage:MTLResourceUsageRead | MTLResourceUsageWrite stages:MTLRenderStageFragment];
                [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:samples > 1 ? 3 : 4 instanceCount:[name isEqual:@"masks"] ? 1 : 40];     // (where a strip's two triangles share a pixel, the M4 may run the function once for both)
                [e endEncoding];
            });
            uint32_t texels[Side * Side];
            [t getBytes:texels bytesPerRow:Side * 4 fromRegion:MTLRegionMake2D(0, 0, Side, Side) mipmapLevel:0];
            printf("%s, %d samples: %08x %08x", name.UTF8String, samples, sum(b.contents, Side * Side * 4), sum(texels, sizeof texels));
            numbers(b.contents, 256, 16), numbers(texels, 256, 16);
        }
}

/* --- layers with samples, and resolving --- */

static void
layers(void)
{
    puts("--- layers with samples");
    static const MTLPixelFormat depths[] = {MTLPixelFormatDepth32Float, MTLPixelFormatDepth16Unorm, MTLPixelFormatDepth32Float_Stencil8};
    for (int k = 0; k < 9; k++) {
        MTLPixelFormat z = depths[k % 3];
        BOOL stencils = z == MTLPixelFormatDepth32Float_Stencil8;
        MTLTextureUsage used = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
        id<MTLTexture> color = texture(MTLTextureType2DMultisampleArray, MTLPixelFormatRGBA32Float, 4, Layers, used), depth = texture(MTLTextureType2DMultisampleArray, z, 4, Layers, used),
                       flat = texture(MTLTextureType2DArray, MTLPixelFormatRGBA32Float, 1, Layers, used), flatDepth = texture(MTLTextureType2DArray, z, 1, Layers, used);
        id<MTLBuffer> out = room(769 * 16), seen = room(Layers * Side * Side * 4), marks = room(Layers * Side * Side);
        MTLDepthStencilDescriptor *s = [MTLDepthStencilDescriptor new];
        s.depthCompareFunction = MTLCompareFunctionLessEqual, s.depthWriteEnabled = YES;
        if (stencils) s.frontFaceStencil = [MTLStencilDescriptor new], s.frontFaceStencil.depthStencilPassOperation = MTLStencilOperationReplace, s.backFaceStencil = s.frontFaceStencil;
        run(^(id<MTLCommandBuffer> c) {
            MTLRenderPassDescriptor *d = [MTLRenderPassDescriptor new];
            d.renderTargetArrayLength = Layers;
            d.colorAttachments[0].texture = color, d.colorAttachments[0].resolveTexture = flat, d.colorAttachments[0].loadAction = MTLLoadActionClear, d.colorAttachments[0].clearColor = MTLClearColorMake(.25, .5, 0, -1),
            d.colorAttachments[0].storeAction = MTLStoreActionStoreAndMultisampleResolve;
            d.depthAttachment.texture = depth, d.depthAttachment.resolveTexture = flatDepth, d.depthAttachment.loadAction = MTLLoadActionClear, d.depthAttachment.clearDepth = .9, d.depthAttachment.storeAction = MTLStoreActionStoreAndMultisampleResolve;
            d.depthAttachment.depthResolveFilter = (MTLMultisampleDepthResolveFilter)(k / 3);
            if (stencils) d.stencilAttachment.texture = depth, d.stencilAttachment.resolveTexture = flatDepth, d.stencilAttachment.loadAction = MTLLoadActionClear, d.stencilAttachment.clearStencil = 77,
                d.stencilAttachment.storeAction = MTLStoreActionStoreAndMultisampleResolve, d.stencilAttachment.stencilResolveFilter = MTLMultisampleStencilResolveFilterDepthResolvedSample;
            id<MTLRenderCommandEncoder> e = [c renderCommandEncoderWithDescriptor:d];
            [e setRenderPipelineState:pipeline(@"stack", stencils ? @"stencils" : @"plain", 4, MTLPixelFormatRGBA32Float, z)], [e setDepthStencilState:[dev newDepthStencilStateWithDescriptor:s]];
            [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4 instanceCount:20];
            [e endEncoding];
            // (in a pass of many layers, the M4 resolves the depth and stencil of the first only: the others have a pass each)
            for (NSUInteger l = 1; l < Layers; l++) {
                MTLRenderPassDescriptor *one = [MTLRenderPassDescriptor new];
                NSArray<MTLRenderPassAttachmentDescriptor *> *to = @[one.depthAttachment, one.stencilAttachment];
                for (MTLRenderPassAttachmentDescriptor *a in stencils ? to : @[to[0]])
                    a.texture = depth, a.resolveTexture = flatDepth, a.slice = a.resolveSlice = l, a.loadAction = MTLLoadActionLoad, a.storeAction = MTLStoreActionStoreAndMultisampleResolve;
                one.depthAttachment.depthResolveFilter = d.depthAttachment.depthResolveFilter, one.stencilAttachment.stencilResolveFilter = d.stencilAttachment.stencilResolveFilter;
                [[c renderCommandEncoderWithDescriptor:one] endEncoding];
            }
            id<MTLComputeCommandEncoder> r = [c computeCommandEncoder];
            [r setComputePipelineState:kernel(@"samples")], [r setTexture:color atIndex:0], [r setTexture:depth atIndex:1], [r setBuffer:out offset:0 atIndex:0];
            [r dispatchThreads:MTLSizeMake(Side, Side, Layers) threadsPerThreadgroup:MTLSizeMake(8, 4, 1)], [r endEncoding];
            id<MTLBlitCommandEncoder> b = [c blitCommandEncoder];
            NSUInteger bytes = z == MTLPixelFormatDepth16Unorm ? 2 : 4;
            for (NSUInteger l = 0; l < Layers; l++) {
                [b copyFromTexture:flatDepth sourceSlice:l sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(Side, Side, 1) toBuffer:seen destinationOffset:l * Side * Side * bytes destinationBytesPerRow:Side * bytes destinationBytesPerImage:Side * Side * bytes
                              options:stencils ? MTLBlitOptionDepthFromDepthStencil : 0];
                if (stencils) [b copyFromTexture:flatDepth sourceSlice:l sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(Side, Side, 1) toBuffer:marks destinationOffset:l * Side * Side destinationBytesPerRow:Side destinationBytesPerImage:Side * Side options:MTLBlitOptionStencilFromDepthStencil];
            }
            [b endEncoding];
        });
        const float(*o)[4] = out.contents;
        printf("depth format %lu, filter %d: %g %g %g %g\n ", (unsigned long)z, k / 3, o[768][0], o[768][1], o[768][2], o[768][3]);
        for (int i = 0; i < 768; i += 5) printf(" %.2f", o[i][i % 4]);
        printf("\n ");
        for (int l = 0; l < Layers; l++) {
            float texels[Side * Side * 4];
            [flat getBytes:texels bytesPerRow:Side * 16 bytesPerImage:Side * Side * 16 fromRegion:MTLRegionMake2D(0, 0, Side, Side) mipmapLevel:0 slice:(NSUInteger)l];
            for (int i = 0; i < Side * Side; i += 7) printf(" %.2f", texels[i * 4 + i % 4]);
        }
        printf("\n ");
        for (int i = 0; i < Layers * Side * Side; i += 3) printf(" %.4f", z == MTLPixelFormatDepth16Unorm ? ((const uint16_t *)seen.contents)[i] / 65535. : ((const float *)seen.contents)[i]);
        if (stencils) {
            printf("\n ");
            for (int i = 0; i < Layers * Side * Side; i += 3) printf(" %u", ((const uint8_t *)marks.contents)[i]);
        }
        printf("\n");
    }
}

/* --- stencil values from the function --- */

static void
feedback(void)
{
    puts("--- stencil from functions");
    for (int k = 0; k < 24; k++) {
        int samples = k & 1 ? 4 : 1, look = k / 2 % 4, filter = k / 8;
        MTLPixelFormat z = MTLPixelFormatDepth32Float_Stencil8;
        id<MTLRenderPipelineState> p = pipeline(@"heap", look & 1 ? @"both" : @"stencils", (NSUInteger)samples, look & 1 ? MTLPixelFormatInvalid : MTLPixelFormatRGBA32Float, z);
        if (!p) continue;
        id<MTLTexture> t = texture(samples > 1 ? MTLTextureType2DMultisample : MTLTextureType2D, z, (NSUInteger)samples, 1, MTLTextureUsageRenderTarget), r = texture(MTLTextureType2D, z, 1, 1, MTLTextureUsageRenderTarget),
                       color = texture(samples > 1 ? MTLTextureType2DMultisample : MTLTextureType2D, MTLPixelFormatRGBA32Float, (NSUInteger)samples, 1, MTLTextureUsageRenderTarget);
        MTLDepthStencilDescriptor *s = [MTLDepthStencilDescriptor new];
        s.depthCompareFunction = look & 2 ? MTLCompareFunctionLess : MTLCompareFunctionAlways, s.depthWriteEnabled = YES;
        MTLStencilDescriptor *f = [MTLStencilDescriptor new];
        f.stencilCompareFunction = (MTLCompareFunction[]){MTLCompareFunctionAlways, MTLCompareFunctionGreater, MTLCompareFunctionNotEqual}[filter], f.readMask = 0x3f, f.writeMask = 0xdf;
        f.depthStencilPassOperation = MTLStencilOperationReplace, f.depthFailureOperation = MTLStencilOperationIncrementWrap, f.stencilFailureOperation = filter == 2 ? MTLStencilOperationReplace : MTLStencilOperationInvert;
        s.frontFaceStencil = s.backFaceStencil = f;
        id<MTLBuffer> depth = room(Side * Side * 4), marks = room(Side * Side);
        run(^(id<MTLCommandBuffer> c) {
            MTLRenderPassDescriptor *d = [MTLRenderPassDescriptor new];
            if (!(look & 1)) d.colorAttachments[0].texture = color, d.colorAttachments[0].loadAction = MTLLoadActionClear;
            d.depthAttachment.texture = d.stencilAttachment.texture = t, d.depthAttachment.loadAction = d.stencilAttachment.loadAction = MTLLoadActionClear, d.stencilAttachment.clearStencil = 9;
            d.depthAttachment.storeAction = d.stencilAttachment.storeAction = samples > 1 ? MTLStoreActionMultisampleResolve : MTLStoreActionStore;
            if (samples > 1) d.depthAttachment.resolveTexture = d.stencilAttachment.resolveTexture = r, d.depthAttachment.depthResolveFilter = (MTLMultisampleDepthResolveFilter)filter,
                d.stencilAttachment.stencilResolveFilter = look & 2 ? MTLMultisampleStencilResolveFilterSample0 : MTLMultisampleStencilResolveFilterDepthResolvedSample;
            id<MTLRenderCommandEncoder> e = [c renderCommandEncoderWithDescriptor:d];
            [e setRenderPipelineState:p], [e setDepthStencilState:[dev newDepthStencilStateWithDescriptor:s]], [e setStencilReferenceValue:200];
            [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4 instanceCount:12];
            [e endEncoding];
            id<MTLBlitCommandEncoder> b = [c blitCommandEncoder];
            [b copyFromTexture:samples > 1 ? r : t sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(Side, Side, 1) toBuffer:depth destinationOffset:0 destinationBytesPerRow:Side * 4 destinationBytesPerImage:Side * Side * 4 options:MTLBlitOptionDepthFromDepthStencil];
            [b copyFromTexture:samples > 1 ? r : t sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(Side, Side, 1) toBuffer:marks destinationOffset:0 destinationBytesPerRow:Side destinationBytesPerImage:Side * Side options:MTLBlitOptionStencilFromDepthStencil];
            [b endEncoding];
        });
        printf("%s, %d samples, depth %d, compare and filter %d", look & 1 ? "depth too" : "stencil", samples, look & 2, filter);
        for (int i = 0; i < Side * Side; i++) printf("%s%u", i % Side ? " " : "\n  ", ((const uint8_t *)marks.contents)[i]);
        printf("\n ");
        for (int i = 0; i < Side * Side; i += 3) printf(" %.3f", ((const float *)depth.contents)[i]);
        printf("\n");
    }
}

/* --- textures read and written --- */

static void
rewrites(void)
{
    puts("--- read and written");
    MTLTextureUsage used = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    id<MTLTexture> a = texture(MTLTextureType2D, MTLPixelFormatRGBA32Float, 1, 1, used), b = texture(MTLTextureType2DArray, MTLPixelFormatRGBA32Float, 1, 2, used), v = texture(MTLTextureType3D, MTLPixelFormatRGBA32Sint, 1, 2, used),
                   line = texture(MTLTextureType1D, MTLPixelFormatRGBA32Float, 1, 1, used), h = texture(MTLTextureType2D, MTLPixelFormatRGBA16Float, 1, 1, used), to = texture(MTLTextureType2D, MTLPixelFormatRGBA32Float, 1, 1, MTLTextureUsageRenderTarget);
    float first[Side * 4];
    for (int i = 0; i < Side * 4; i++) first[i] = (float)i;
    [line replaceRegion:MTLRegionMake1D(0, Side) mipmapLevel:0 withBytes:first bytesPerRow:0];
    run(^(id<MTLCommandBuffer> c) {
        MTLRenderPassDescriptor *d = [MTLRenderPassDescriptor new];
        d.colorAttachments[0].texture = to, d.colorAttachments[0].loadAction = MTLLoadActionClear, d.colorAttachments[0].storeAction = MTLStoreActionStore;
        id<MTLRenderCommandEncoder> e = [c renderCommandEncoderWithDescriptor:d];
        [e setRenderPipelineState:pipeline(@"writes", @"rewrites", 1, MTLPixelFormatRGBA32Float, MTLPixelFormatInvalid)], [e setVertexTexture:a atIndex:0], [e setFragmentTexture:b atIndex:0], [e setFragmentTexture:v atIndex:1], [e setFragmentTexture:line atIndex:2];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [e endEncoding];
        id<MTLComputeCommandEncoder> k = [c computeCommandEncoder];
        [k setComputePipelineState:kernel(@"again")], [k setTexture:h atIndex:0], [k dispatchThreads:MTLSizeMake(Side, Side, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)], [k endEncoding];
    });
    static float texels[Side * Side * 4];
    NSUInteger row = Side * 16, image = Side * Side * 16;
    [a getBytes:texels bytesPerRow:row fromRegion:MTLRegionMake2D(0, 0, Side, Side) mipmapLevel:0];
    for (int i = 0; i < 16; i++) printf(" %g", texels[(i / 4 * Side) * 4 + i % 4]);
    printf("\n");
    for (NSUInteger i = 0; i < 2; i++) [b getBytes:texels bytesPerRow:row bytesPerImage:image fromRegion:MTLRegionMake2D(0, 0, Side, Side) mipmapLevel:0 slice:i], printf(" %08x", sum(texels, image));
    for (NSUInteger i = 0; i < 2; i++) [v getBytes:texels bytesPerRow:row bytesPerImage:image fromRegion:MTLRegionMake3D(0, 0, i, Side, Side, 1) mipmapLevel:0 slice:0], printf(" %08x", sum(texels, image));
    [line getBytes:texels bytesPerRow:0 fromRegion:MTLRegionMake1D(0, Side) mipmapLevel:0], printf(" %08x", sum(texels, row));
    [h getBytes:texels bytesPerRow:Side * 8 fromRegion:MTLRegionMake2D(0, 0, Side, Side) mipmapLevel:0], printf(" %08x", sum(texels, image / 2));
    [to getBytes:texels bytesPerRow:row fromRegion:MTLRegionMake2D(0, 0, Side, Side) mipmapLevel:0], printf(" %08x\n", sum(texels, image));
}

/* --- quads and uneven threadgroups --- */

static void
quads(void)
{
    puts("--- quads");
    id<MTLBuffer> out = room(64 * 90 * 4);
    id<MTLTexture> to = texture(MTLTextureType2D, MTLPixelFormatRGBA32Float, 1, 1, MTLTextureUsageRenderTarget);
    run(^(id<MTLCommandBuffer> c) {
        id<MTLComputeCommandEncoder> k = [c computeCommandEncoder];
        [k setComputePipelineState:kernel(@"quads")], [k setBuffer:out offset:0 atIndex:0], [k dispatchThreads:MTLSizeMake(64, 1, 1) threadsPerThreadgroup:MTLSizeMake(40, 1, 1)], [k endEncoding];
        MTLRenderPassDescriptor *d = [MTLRenderPassDescriptor new];
        d.colorAttachments[0].texture = to, d.colorAttachments[0].loadAction = MTLLoadActionClear, d.colorAttachments[0].storeAction = MTLStoreActionStore;
        id<MTLRenderCommandEncoder> e = [c renderCommandEncoderWithDescriptor:d];
        [e setRenderPipelineState:pipeline(@"heap", @"beside", 1, MTLPixelFormatRGBA32Float, MTLPixelFormatInvalid)], [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4], [e endEncoding];
    });
    const float *v = out.contents;
    for (int i = 0; i < 64 * 90; i++) printf("%s%g", i % 90 ? " " : "\n  ", v[i]);
    static float texels[Side * Side * 4];
    [to getBytes:texels bytesPerRow:Side * 16 fromRegion:MTLRegionMake2D(0, 0, Side, Side) mipmapLevel:0];
    for (int i = 0; i < Side * Side * 4; i++) printf("%s%g", i % 64 ? " " : "\n  ", texels[i]);
    printf("\n--- uneven threadgroups\n");
    static const NSUInteger sizes[][6] = {{10, 7, 3, 4, 4, 2}, {33, 1, 1, 32, 1, 1}, {5, 5, 1, 8, 8, 1}, {64, 3, 1, 48, 2, 1}, {1, 1, 9, 2, 2, 4}};
    for (int k = 0; k < 5; k++) {
        const NSUInteger *s = sizes[k], all = s[0] * s[1] * s[2];
        id<MTLBuffer> o = room(all * 32);
        run(^(id<MTLCommandBuffer> c) {
            id<MTLComputeCommandEncoder> e = [c computeCommandEncoder];
            [e setComputePipelineState:kernel(@"uneven")], [e setBuffer:o offset:0 atIndex:0], [e setThreadgroupMemoryLength:16 atIndex:0];
            [e dispatchThreads:MTLSizeMake(s[0], s[1], s[2]) threadsPerThreadgroup:MTLSizeMake(s[3], s[4], s[5])], [e endEncoding];
        });
        printf("%lu", (unsigned long)all);
        for (NSUInteger i = 0; i < all * 8; i++) printf("%s%u", i % 8 ? " " : i % 32 ? ", " : "\n  ", ((const uint32_t *)o.contents)[i]);
        printf("\n");
    }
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
        orders(), layers(), feedback(), rewrites(), quads();
    }
    return 0;
}
