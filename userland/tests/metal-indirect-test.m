// SPDX-License-Identifier: MIT OR Apache-2.0
// Indirect command buffers: draws and dispatches encoded ahead by the CPU and by kernels, then run, reset and copied.
// On macOS's device and Finch's; the first line differs. Each command that runs has all it needs, or was reset.
#import <Metal/Metal.h>
#import <dlfcn.h>

#define P(x) printf("  %s = %lld\n", #x, (long long)(x))

static id<MTLDevice> dev;
static id<MTLCommandQueue> queue;
static id<MTLLibrary> shaders;
enum { Side = 12, Commands = 8 };

static NSString *const source =
    @"#include <metal_stdlib>\n#include <metal_command_buffer>\nusing namespace metal;\n"
     "struct V { float4 at [[position]]; float size [[point_size]]; uint which [[flat]]; };\n"
     "vertex V plain(uint i [[vertex_id]], uint n [[instance_id]], uint base [[base_instance]], constant float4 *p [[buffer(0)]], constant float4 &move [[buffer(1)]]) {\n"
     "    V v; v.at = float4((p[i].xy + move.xy + float2(n - base, 0) * move.z) / 6 - 1, p[i].z, 1); v.size = 1; v.which = n + 10 * i / 16; return v; }\n"
     "struct A { float3 at [[attribute(0)]]; float2 move [[attribute(1)]]; };\n"
     "vertex V fetched(A a [[stage_in]], uint n [[instance_id]]) { V v; v.at = float4((a.at.xy + a.move) / 6 - 1, a.at.z, 1); v.size = 1; v.which = n; return v; }\n"
     "fragment uint paint(V v [[stage_in]], constant uint &color [[buffer(0)]]) { return color + v.which; }\n"
     "fragment uint other(V v [[stage_in]], constant uint &color [[buffer(0)]]) { return color * 2 + v.which; }\n"
     // What kernels encode with.
     "struct R { command_buffer to [[id(0)]]; render_pipeline_state p [[id(1)]]; array<render_pipeline_state, 2> more [[id(2)]]; command_buffer from [[id(4)]]; };\n"
     "kernel void draws(device R &r [[buffer(0)]], constant float4 *p [[buffer(1)]], device float4 *move [[buffer(2)]], constant uint *colors [[buffer(3)]],\n"
     "    device ushort *few [[buffer(4)]], device uint *many [[buffer(5)]], constant bool2 &sets [[buffer(6)]], device ulong *size [[buffer(7)]], uint i [[thread_position_in_grid]]) {\n"
     "    render_command c(r.to, i); c.reset(); if (i == 0) size[0] = r.to.size();\n"
     "    if (sets.x) c.set_render_pipeline_state(i % 2 ? r.more[1] : r.p);\n"
     "    if (sets.y) { c.set_vertex_buffer(p, 0); c.set_vertex_buffer(move + i, 1); c.set_fragment_buffer(colors + i, 0); }\n"
     "    switch (i) {\n"
     "    case 0: c.draw_primitives(primitive_type::triangle, 0, 3, 1, 0); break;\n"
     "    case 1: c.draw_primitives(primitive_type::triangle_strip, 3, 4, 2, 5); break;\n"
     "    case 2: c.draw_indexed_primitives(primitive_type::triangle, 6, few, 1, 0, 0); break;\n"
     "    case 3: c.draw_indexed_primitives(primitive_type::line, 4, many + 1, 2, 3, 1); break;\n"
     "    case 4: c.draw_primitives(primitive_type::point, 0, 7, 1); break;\n"
     "    case 5: c.draw_primitives(primitive_type::line_strip, 0, 5, 1); break;\n"
     "    case 6: break;\n"
     "    default: c.draw_indexed_primitives(primitive_type::triangle_strip, 4, few + 6, 3); } }\n"
     "kernel void copies(device R &r [[buffer(0)]], uint i [[thread_position_in_grid]]) { render_command c(r.to, 7 - i); render_command from(r.from, i); c.copy_command(from); }\n"
     "struct K { command_buffer to [[id(0)]]; compute_pipeline_state p [[id(1)]]; };\n"
     "kernel void dispatches(device K &k [[buffer(0)]], device uint *out [[buffer(1)]], constant uint *add [[buffer(2)]], constant bool2 &sets [[buffer(3)]], uint i [[thread_position_in_grid]]) {\n"
     "    compute_command c(k.to, i); c.reset(); if (sets.x) c.set_compute_pipeline_state(k.p);\n"
     "    if (sets.y) { c.set_kernel_buffer(out + i * 64, 0); c.set_kernel_buffer(add + i, 1); }\n"
     "    c.set_threadgroup_memory_length(16 + 16 * i, 0); c.set_barrier();\n"
     "    if (i % 2) c.concurrent_dispatch_threadgroups(uint3(2, 1, 1), uint3(4, 1 + i, 1)); else c.concurrent_dispatch_threads(uint3(5 + i, 3, 1), uint3(4, 2, 1)); }\n"
     "kernel void work(device atomic_uint *out [[buffer(0)]], constant uint &add [[buffer(1)]], threadgroup uint *t [[threadgroup(0)]], uint3 at [[thread_position_in_grid]],\n"
     "    uint3 all [[threads_per_grid]], uint in [[thread_index_in_threadgroup]], uint3 group [[threadgroup_position_in_grid]]) {\n"
     "    if (in == 0) t[1] = add + group.x * 100; threadgroup_barrier(mem_flags::mem_threadgroup);\n"
     "    atomic_fetch_add_explicit(&out[at.y * all.x + at.x], t[1] + 1, memory_order_relaxed); }\n"
     "struct I { uint v [[attribute(0)]]; };\n"
     "kernel void staged(I in [[stage_in]], device uint *out [[buffer(0)]], uint2 at [[thread_position_in_grid]], uint2 o [[grid_origin]]) { out[at.x] = in.v * 10 + o.x; }\n"
     "kernel void range(device uint2 &r [[buffer(0)]]) { r = uint2(1, 5); }\n"
     "kernel void idle(texture2d<uint> t [[texture(0)]], sampler s [[sampler(0)]]) {}\n"
     "kernel void texel(texture2d<uint> t [[texture(0)]], device uint *o [[buffer(0)]]) { o[0] = t.read(uint2(0)).x; }\n"
     "kernel void sampled(texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]], device float *o [[buffer(0)]]) { o[0] = t.sample(s, 0, level(0)).x; }\n"
     "fragment uint looks(V v [[stage_in]], texture2d<uint> t [[texture(0)]]) { return t.read(uint2(0)).x; }\n"
     "fragment uint still() { return 1; }\n"
     "vertex float4 placed(uint i [[vertex_id]], texture2d<float> t [[texture(0)]]) { return t.read(uint2(i, 0)); }\n";

/* --- small things --- */

static void
run(id<MTLCommandBuffer> c)
{
    [c commit], [c waitUntilCompleted];
    if (c.status == MTLCommandBufferStatusCompleted) return;
    printf("the GPU failed: %s\n", c.error.localizedDescription.UTF8String);
    exit(1);                                                 // (nothing more on it)
}
static id<MTLBuffer> bytes(const void *p, size_t n) { return [dev newBufferWithBytes:p length:n options:0]; }
static id<MTLRenderPipelineState>
drawing(NSString *vertex, NSString *fragment, MTLVertexDescriptor *v)
{
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [shaders newFunctionWithName:vertex], d.fragmentFunction = fragment ? [shaders newFunctionWithName:fragment] : nil, d.vertexDescriptor = v;
    d.colorAttachments[0].pixelFormat = MTLPixelFormatR32Uint, d.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float, d.supportIndirectCommandBuffers = YES;
    if (!fragment) d.rasterizationEnabled = NO;
    NSError *error = nil;
    id<MTLRenderPipelineState> p = [dev newRenderPipelineStateWithDescriptor:d error:&error];
    if (!p) printf("no pipeline: %s\n", error.localizedDescription.UTF8String);
    return p;
}
static id<MTLComputePipelineState>
computing(NSString *name, BOOL indirect, MTLStageInputOutputDescriptor *in)
{
    MTLComputePipelineDescriptor *d = [MTLComputePipelineDescriptor new];
    d.computeFunction = [shaders newFunctionWithName:name], d.supportIndirectCommandBuffers = indirect, d.stageInputDescriptor = in;
    NSError *error = nil;
    id<MTLComputePipelineState> p = [dev newComputePipelineStateWithDescriptor:d options:0 reflection:nil error:&error];
    if (!p) printf("no pipeline %s: %s\n", name.UTF8String, error.localizedDescription.UTF8String);
    return p;
}
static id<MTLTexture>
target(MTLPixelFormat f)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:f width:Side height:Side mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget, d.storageMode = f == MTLPixelFormatR32Uint ? MTLStorageModeShared : MTLStorageModePrivate;
    return [dev newTextureWithDescriptor:d];
}
static void
show(const char *what, id<MTLTexture> t)
{
    uint32_t v[Side][Side];
    [t getBytes:v bytesPerRow:sizeof v[0] fromRegion:MTLRegionMake2D(0, 0, Side, Side) mipmapLevel:0];
    printf("%s\n", what);
    for (int y = 0; y < Side; y++) {
        for (int x = 0; x < Side; x++) printf(" %3u", v[y][x]);
        puts("");
    }
}

/* --- drawing --- */

static id<MTLBuffer> places, moves, colors, few, many;
static id<MTLRenderPipelineState> one, two;

static void
resources(void)
{
    const float at[][4] = {{0, 0, .5}, {5, 0, .5}, {0, 5, .5}, {0, 6, .5}, {3, 6, .5}, {0, 9, .5}, {3, 9, .5}, {6, 6, .5}, {11, 6, .5}, {6, 11, .5}, {11, 11, .5},
                           {.5, 11.5, .5}, {5.5, 11.5, .5}, {8.5, 1.5, .5}, {8.5, 4.5, .5}, {10.5, .5, .5}};
    float move[Commands][4];
    uint32_t color[Commands];
    for (int i = 0; i < Commands; i++) move[i][0] = i % 3, move[i][1] = i / 3, move[i][2] = 4, move[i][3] = 0, color[i] = 100 + 100 * (uint32_t)i;
    const uint16_t a[] = {7, 8, 9, 8, 10, 9, 0, 1, 2, 3};
    const uint32_t b[] = {0, 8, 9, 10, 11, 12};
    places = bytes(at, sizeof at), moves = bytes(move, sizeof move), colors = bytes(color, sizeof color), few = bytes(a, sizeof a), many = bytes(b, sizeof b);
}
static id<MTLIndirectCommandBuffer>
buffer(BOOL pipeline, BOOL buffers, void (^more)(MTLIndirectCommandBufferDescriptor *))
{
    MTLIndirectCommandBufferDescriptor *d = [MTLIndirectCommandBufferDescriptor new];
    d.commandTypes = MTLIndirectCommandTypeDraw | MTLIndirectCommandTypeDrawIndexed, d.inheritPipelineState = pipeline, d.inheritBuffers = buffers;
    if (!buffers) d.maxVertexBufferBindCount = 3, d.maxFragmentBufferBindCount = 1;
    if (more) more(d);
    id<MTLIndirectCommandBuffer> b = [dev newIndirectCommandBufferWithDescriptor:d maxCommandCount:Commands options:0];
    if (!b) puts("no indirect command buffer"), exit(1);
    [b resetWithRange:NSMakeRange(0, Commands)];
    return b;
}
/* Runs commands (what's inherited is there in any case). */
static void
draw(const char *what, void (^with)(id<MTLRenderCommandEncoder>))
{
    MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor new];
    p.colorAttachments[0].texture = target(MTLPixelFormatR32Uint), p.colorAttachments[0].loadAction = MTLLoadActionClear, p.colorAttachments[0].storeAction = MTLStoreActionStore;
    p.depthAttachment.texture = target(MTLPixelFormatDepth32Float), p.depthAttachment.loadAction = MTLLoadActionClear, p.depthAttachment.clearDepth = .7;
    id<MTLCommandBuffer> c = [queue commandBuffer];
    id<MTLRenderCommandEncoder> e = [c renderCommandEncoderWithDescriptor:p];
    [e setRenderPipelineState:one];
    [e setVertexBuffer:places offset:0 atIndex:0], [e setVertexBuffer:moves offset:32 atIndex:1], [e setFragmentBuffer:colors offset:0 atIndex:0];
    for (id<MTLBuffer> b in @[places, moves, colors, few, many]) [e useResource:b usage:MTLResourceUsageRead stages:MTLRenderStageVertex | MTLRenderStageFragment];
    with(e);
    [e endEncoding], run(c);
    show(what, p.colorAttachments[0].texture);
}
static void
fill(id<MTLIndirectCommandBuffer> b, BOOL pipeline, BOOL buffers)
{
    for (NSUInteger i = 0; i < Commands; i++) {
        id<MTLIndirectRenderCommand> c = [b indirectRenderCommandAtIndex:i];
        if (!pipeline) [c setRenderPipelineState:i % 2 ? two : one];
        if (!buffers) [c setVertexBuffer:places offset:0 atIndex:0], [c setVertexBuffer:moves offset:16 * i atIndex:1], [c setFragmentBuffer:colors offset:4 * i atIndex:0];
        switch (i) {
        case 0: [c drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3 instanceCount:1 baseInstance:0]; break;
        case 1: [c drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:3 vertexCount:4 instanceCount:2 baseInstance:5]; break;
        case 2: [c drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:6 indexType:MTLIndexTypeUInt16 indexBuffer:few indexBufferOffset:0 instanceCount:1 baseVertex:0 baseInstance:0]; break;
        case 3: [c drawIndexedPrimitives:MTLPrimitiveTypeLine indexCount:4 indexType:MTLIndexTypeUInt32 indexBuffer:many indexBufferOffset:4 instanceCount:2 baseVertex:3 baseInstance:1]; break;
        case 4: [c drawPrimitives:MTLPrimitiveTypePoint vertexStart:0 vertexCount:7 instanceCount:1 baseInstance:0]; break;
        case 5: [c drawPrimitives:MTLPrimitiveTypeLineStrip vertexStart:0 vertexCount:5 instanceCount:1 baseInstance:0]; break;
        case 6: [c reset]; break;
        default: [c drawIndexedPrimitives:MTLPrimitiveTypeTriangleStrip indexCount:4 indexType:MTLIndexTypeUInt16 indexBuffer:few indexBufferOffset:12 instanceCount:3 baseVertex:0 baseInstance:0];
        }
    }
}
/* The same commands, by a kernel. */
static void
encode(id<MTLIndirectCommandBuffer> b, BOOL pipeline, BOOL buffers)
{
    id<MTLComputePipelineState> k = computing(@"draws", NO, nil);
    id<MTLArgumentEncoder> a = [[shaders newFunctionWithName:@"draws"] newArgumentEncoderWithBufferIndex:0];
    id<MTLBuffer> held = [dev newBufferWithLength:a.encodedLength options:0], size = [dev newBufferWithLength:8 options:0];
    [a setArgumentBuffer:held offset:0];
    [a setIndirectCommandBuffer:b atIndex:0], [a setRenderPipelineState:one atIndex:1];
    id<MTLRenderPipelineState> both[] = {one, two};
    [a setRenderPipelineStates:both withRange:NSMakeRange(2, 2)];
    [a setIndirectCommandBuffer:b atIndex:4];
    id<MTLCommandBuffer> c = [queue commandBuffer];
    id<MTLComputeCommandEncoder> e = [c computeCommandEncoder];
    [e setComputePipelineState:k];
    [e useResource:b usage:MTLResourceUsageWrite];
    id<MTLBuffer> all[] = {held, places, moves, colors, few, many};
    for (NSUInteger i = 0; i < 6; i++) [e setBuffer:all[i] offset:0 atIndex:i];
    const bool sets[2] = {!pipeline, !buffers};
    [e setBytes:sets length:2 atIndex:6], [e setBuffer:size offset:0 atIndex:7];
    [e dispatchThreads:MTLSizeMake(Commands, 1, 1) threadsPerThreadgroup:MTLSizeMake(Commands, 1, 1)];
    [e endEncoding], run(c);
    printf("a kernel sees %llu commands\n", *(uint64_t *)size.contents);
}
static void
drawings(void)
{
    one = drawing(@"plain", @"paint", nil), two = drawing(@"plain", @"other", nil);
    for (int how = 0; how < 8; how++) {
        BOOL pipeline = how & 1, buffers = how >> 1 & 1, gpu = how >> 2;
        id<MTLIndirectCommandBuffer> b = buffer(pipeline, buffers, nil);
        if (gpu) encode(b, pipeline, buffers);
        else fill(b, pipeline, buffers);
        char name[100];
        snprintf(name, sizeof name, "--- by %s, pipeline %s, buffers %s", gpu ? "a kernel" : "the CPU", pipeline ? "inherited" : "set", buffers ? "inherited" : "set");
        draw(name, ^(id<MTLRenderCommandEncoder> e) { [e executeCommandsInBuffer:b withRange:NSMakeRange(0, Commands)]; });
        if (how != 0 && how != 4) continue;
        draw("a part", ^(id<MTLRenderCommandEncoder> e) { [e executeCommandsInBuffer:b withRange:NSMakeRange(1, 2)]; });
        draw("one by one, the last first", ^(id<MTLRenderCommandEncoder> e) {
          for (NSUInteger i = Commands; i--;) [e executeCommandsInBuffer:b withRange:NSMakeRange(i, 1)];
        });
        const uint32_t range[] = {9, 2, 4, 0, 0};
        id<MTLBuffer> r = bytes(range, sizeof range);
        draw("those a buffer says", ^(id<MTLRenderCommandEncoder> e) { [e executeCommandsInBuffer:b indirectBuffer:r indirectBufferOffset:4]; });
        draw("none", ^(id<MTLRenderCommandEncoder> e) { [e executeCommandsInBuffer:b indirectBuffer:r indirectBufferOffset:12]; });

        // Reset and copied: by the CPU, a blit and a kernel.
        id<MTLIndirectCommandBuffer> to = buffer(NO, NO, nil);
        id<MTLCommandBuffer> c = [queue commandBuffer];
        id<MTLBlitCommandEncoder> blit = [c blitCommandEncoder];
        [blit copyIndirectCommandBuffer:b sourceRange:NSMakeRange(0, 3) destination:to destinationIndex:4];
        [blit copyIndirectCommandBuffer:b sourceRange:NSMakeRange(3, 1) destination:to destinationIndex:0];
        [blit resetCommandsInBuffer:to withRange:NSMakeRange(5, 1)];
        [blit optimizeIndirectCommandBuffer:to withRange:NSMakeRange(0, Commands)];
        [blit endEncoding], run(c);
        draw("copied by a blit", ^(id<MTLRenderCommandEncoder> e) { [e executeCommandsInBuffer:to withRange:NSMakeRange(0, Commands)]; });
        [to resetWithRange:NSMakeRange(6, 1)];
        draw("one reset", ^(id<MTLRenderCommandEncoder> e) { [e executeCommandsInBuffer:to withRange:NSMakeRange(0, Commands)]; });
        id<MTLArgumentEncoder> a = [[shaders newFunctionWithName:@"copies"] newArgumentEncoderWithBufferIndex:0];
        id<MTLBuffer> held = [dev newBufferWithLength:a.encodedLength options:0];
        id<MTLIndirectCommandBuffer> back = buffer(NO, NO, nil);
        [a setArgumentBuffer:held offset:0], [a setIndirectCommandBuffer:back atIndex:0], [a setIndirectCommandBuffer:b atIndex:4];
        c = [queue commandBuffer];
        id<MTLComputeCommandEncoder> e = [c computeCommandEncoder];
        [e setComputePipelineState:computing(@"copies", NO, nil)], [e setBuffer:held offset:0 atIndex:0];
        [e useResource:back usage:MTLResourceUsageWrite], [e useResource:b usage:MTLResourceUsageRead];
        [e dispatchThreads:MTLSizeMake(Commands, 1, 1) threadsPerThreadgroup:MTLSizeMake(4, 1, 1)];
        [e endEncoding], run(c);
        draw("copied by a kernel, the other way round", ^(id<MTLRenderCommandEncoder> x) { [x executeCommandsInBuffer:back withRange:NSMakeRange(0, Commands)]; });
    }
}

/* Vertices from a descriptor, with a stride of their own. */
static void
fetched(void)
{
    MTLVertexDescriptor *v = [MTLVertexDescriptor new];
    v.attributes[0].format = MTLVertexFormatFloat3, v.attributes[1].format = MTLVertexFormatFloat2, v.attributes[1].bufferIndex = 1;
    v.layouts[0].stride = MTLBufferLayoutStrideDynamic, v.layouts[1].stride = 16, v.layouts[1].stepFunction = MTLVertexStepFunctionPerInstance;
    id<MTLRenderPipelineState> p = drawing(@"fetched", @"paint", v);
    id<MTLIndirectCommandBuffer> b = buffer(NO, NO, ^(MTLIndirectCommandBufferDescriptor *d) { d.supportDynamicAttributeStride = YES; });
    for (NSUInteger i = 0; i < 2; i++) {
        id<MTLIndirectRenderCommand> c = [b indirectRenderCommandAtIndex:i];
        [c setRenderPipelineState:p], [c setVertexBuffer:places offset:0 attributeStride:16 << i atIndex:0], [c setVertexBuffer:moves offset:0 atIndex:1];
        [c setFragmentBuffer:colors offset:4 * i atIndex:0];
        [c drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3 instanceCount:2 baseInstance:i * 3];
    }
    draw("--- vertices from a descriptor", ^(id<MTLRenderCommandEncoder> e) { [e executeCommandsInBuffer:b withRange:NSMakeRange(0, 2)]; });
}

/* --- computing --- */

static void
results(const char *what, id<MTLBuffer> out)
{
    printf("%s:", what);
    const uint32_t *v = out.contents;
    for (NSUInteger i = 0; i < out.length / 4; i++) {
        if (i % 64 == 0) printf("\n ");
        if (v[i]) printf(" %lu:%u", (unsigned long)i % 64, v[i]);
    }
    puts("");
    memset(out.contents, 0, out.length);
}
static void
dispatches(void)
{
    id<MTLComputePipelineState> work = computing(@"work", YES, nil), encoder = computing(@"dispatches", NO, nil);
    const uint32_t add[4] = {1, 20, 300, 4000};
    id<MTLBuffer> out = [dev newBufferWithLength:4 * 64 * 4 options:0], adds = bytes(add, sizeof add);
    for (int how = 0; how < 8; how++) {
        BOOL pipeline = how & 1, buffers = how >> 1 & 1, gpu = how >> 2;
        MTLIndirectCommandBufferDescriptor *d = [MTLIndirectCommandBufferDescriptor new];
        d.commandTypes = MTLIndirectCommandTypeConcurrentDispatch | MTLIndirectCommandTypeConcurrentDispatchThreads, d.inheritPipelineState = pipeline, d.inheritBuffers = buffers;
        if (!buffers) d.maxKernelBufferBindCount = 2;
        id<MTLIndirectCommandBuffer> b = [dev newIndirectCommandBufferWithDescriptor:d maxCommandCount:4 options:0];
        [b resetWithRange:NSMakeRange(0, 4)];
        id<MTLCommandBuffer> c = [queue commandBuffer];
        if (gpu) {
            id<MTLArgumentEncoder> a = [[shaders newFunctionWithName:@"dispatches"] newArgumentEncoderWithBufferIndex:0];
            id<MTLBuffer> held = [dev newBufferWithLength:a.encodedLength options:0];
            [a setArgumentBuffer:held offset:0], [a setIndirectCommandBuffer:b atIndex:0], [a setComputePipelineState:work atIndex:1];
            id<MTLComputeCommandEncoder> e = [c computeCommandEncoder];
            const bool sets[2] = {!pipeline, !buffers};
            [e setComputePipelineState:encoder], [e useResource:b usage:MTLResourceUsageWrite];
            [e setBuffer:held offset:0 atIndex:0], [e setBuffer:out offset:0 atIndex:1], [e setBuffer:adds offset:0 atIndex:2], [e setBytes:sets length:2 atIndex:3];
            [e dispatchThreads:MTLSizeMake(4, 1, 1) threadsPerThreadgroup:MTLSizeMake(4, 1, 1)];
            [e endEncoding];
        } else
            for (NSUInteger i = 0; i < 4; i++) {
                id<MTLIndirectComputeCommand> x = [b indirectComputeCommandAtIndex:i];
                if (!pipeline) [x setComputePipelineState:work];
                if (!buffers) [x setKernelBuffer:out offset:i * 256 atIndex:0], [x setKernelBuffer:adds offset:i * 4 atIndex:1];
                [x setThreadgroupMemoryLength:16 + 16 * i atIndex:0], [x setBarrier];
                if (i % 2) [x concurrentDispatchThreadgroups:MTLSizeMake(2, 1, 1) threadsPerThreadgroup:MTLSizeMake(4, 1 + i, 1)];
                else [x concurrentDispatchThreads:MTLSizeMake(5 + i, 3, 1) threadsPerThreadgroup:MTLSizeMake(4, 2, 1)];
            }
        id<MTLComputeCommandEncoder> e = [c computeCommandEncoder];
        [e setComputePipelineState:work], [e setBuffer:out offset:0 atIndex:0], [e setBuffer:adds offset:4 atIndex:1], [e setThreadgroupMemoryLength:64 atIndex:0];
        [e useResource:out usage:MTLResourceUsageRead | MTLResourceUsageWrite], [e useResource:adds usage:MTLResourceUsageRead], [e useResource:b usage:MTLResourceUsageRead];
        [e executeCommandsInBuffer:b withRange:NSMakeRange(0, 4)];
        [e endEncoding], run(c);
        char name[100];
        snprintf(name, sizeof name, "--- dispatches by %s, pipeline %s, buffers %s", gpu ? "a kernel" : "the CPU", pipeline ? "inherited" : "set", buffers ? "inherited" : "set");
        results(name, out);
    }

    // Which ones to run is worked out by the GPU.
    MTLIndirectCommandBufferDescriptor *d = [MTLIndirectCommandBufferDescriptor new];
    d.commandTypes = MTLIndirectCommandTypeConcurrentDispatchThreads, d.maxKernelBufferBindCount = 3, d.inheritPipelineState = NO;
    id<MTLIndirectCommandBuffer> b = [dev newIndirectCommandBufferWithDescriptor:d maxCommandCount:Commands options:0];
    [b resetWithRange:NSMakeRange(0, Commands)];
    MTLStageInputOutputDescriptor *in = [MTLStageInputOutputDescriptor new];
    in.attributes[0].format = MTLAttributeFormatUInt, in.attributes[0].bufferIndex = 1;
    in.layouts[1].stride = 4, in.layouts[1].stepFunction = MTLStepFunctionThreadPositionInGridX;
    id<MTLComputePipelineState> staged = computing(@"staged", YES, in);
    uint32_t v[32];
    for (uint32_t i = 0; i < 32; i++) v[i] = i + 1;
    id<MTLBuffer> values = bytes(v, sizeof v), range = [dev newBufferWithLength:8 options:0];
    for (NSUInteger i = 0; i < Commands; i++) {
        id<MTLIndirectComputeCommand> x = [b indirectComputeCommandAtIndex:i];
        if (i == 4) continue;
        [x setComputePipelineState:staged], [x setKernelBuffer:out offset:i * 32 atIndex:0], [x setKernelBuffer:values offset:0 atIndex:1];
        [x setStageInRegion:MTLRegionMake1D(i, 4)], [x concurrentDispatchThreads:MTLSizeMake(4, 1, 1) threadsPerThreadgroup:MTLSizeMake(4, 1, 1)];
    }
    id<MTLCommandBuffer> c = [queue commandBuffer];
    id<MTLComputeCommandEncoder> e = [c computeCommandEncoder];
    [e setComputePipelineState:computing(@"range", NO, nil)], [e setBuffer:range offset:0 atIndex:0];
    [e dispatchThreads:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)];
    [e memoryBarrierWithScope:MTLBarrierScopeBuffers];
    [e useResource:out usage:MTLResourceUsageRead | MTLResourceUsageWrite], [e useResource:values usage:MTLResourceUsageRead], [e useResource:b usage:MTLResourceUsageRead];
    [e executeCommandsInBuffer:b indirectBuffer:range indirectBufferOffset:0];
    [e endEncoding], run(c);
    results("--- a range the GPU wrote", out);
}

/* --- what they are --- */

static void
objects(void)
{
    puts("--- objects");
    id<MTLIndirectCommandBuffer> b = buffer(NO, NO, nil);
    P(b.size), P(b.gpuResourceID._impl != 0), P(b.storageMode), P(b.cpuCacheMode), P(b.hazardTrackingMode), P(b.resourceOptions), P(b.allocatedSize > 0), P(b.label == nil);
    P(b.heap == nil), P(b.heapOffset), P(b.isAliasable), P(b.device == dev), P([b setPurgeableState:MTLPurgeableStateKeepCurrent]);
    P([b conformsToProtocol:@protocol(MTLIndirectCommandBuffer)]), P([[b indirectRenderCommandAtIndex:1] conformsToProtocol:@protocol(MTLIndirectRenderCommand)]);
    b.label = @"mine", puts(b.label.UTF8String);
    P(one.supportIndirectCommandBuffers), P(one.gpuResourceID._impl != 0), P(computing(@"work", NO, nil).gpuResourceID._impl), P(computing(@"work", YES, nil).gpuResourceID._impl != 0);
    computing(@"idle", YES, nil), computing(@"texel", YES, nil), computing(@"sampled", YES, nil), drawing(@"plain", @"looks", nil), drawing(@"placed", nil, nil), drawing(@"placed", @"still", nil);
    MTLComputePipelineReflection *r = nil;
    [dev newComputePipelineStateWithFunction:[shaders newFunctionWithName:@"draws"] options:MTLPipelineOptionBindingInfo | MTLPipelineOptionBufferTypeInfo reflection:&r error:nil];
    for (MTLStructMember *m in [(id<MTLBufferBinding>)r.bindings[0] bufferStructType].members)
        printf("  %s: %lu at %lu, index %lu, %lu of %lu, %lu apart\n", m.name.UTF8String, (unsigned long)m.dataType, (unsigned long)m.offset, (unsigned long)m.argumentIndex,
               (unsigned long)m.arrayType.arrayLength, (unsigned long)m.arrayType.elementType, (unsigned long)m.arrayType.argumentIndexStride);
    NSMutableArray *all = [NSMutableArray array];
    const MTLDataType types[] = {MTLDataTypeIndirectCommandBuffer, MTLDataTypeRenderPipeline, MTLDataTypeComputePipeline, MTLDataTypeInt};
    for (NSUInteger i = 0; i < 4; i++) {
        MTLArgumentDescriptor *a = [MTLArgumentDescriptor argumentDescriptor];
        a.dataType = types[i], a.index = i * 2, a.arrayLength = i == 1 ? 2 : 0;
        [all addObject:a];
    }
    id<MTLArgumentEncoder> a = [dev newArgumentEncoderWithArguments:all];
    P(a.encodedLength), P(a.alignment);
    @try {
        [[b indirectRenderCommandAtIndex:0] setCullMode:MTLCullModeBack];
    } @catch (NSException *e) { printf("setCullMode: %s, %s\n", e.name.UTF8String, e.reason.UTF8String); }
}

int
main(void)
{
    @autoreleasepool {
        setenv("FINCH_METAL_SOFTWARE", "1", 1);
        dev = MTLCreateSystemDefaultDevice();
        Dl_info where = {};
        dladdr((const void *)MTLCreateSystemDefaultDevice, &where);
        printf("%s %s\n", dev.name.UTF8String, where.dli_fname);
        NSError *error = nil;
        shaders = [dev newLibraryWithSource:source options:nil error:&error];
        if (!shaders) return printf("no library: %s\n", error.localizedDescription.UTF8String), 1;
        queue = [dev newCommandQueue];
        resources(), drawings(), fetched(), dispatches(), objects();
    }
    return 0;
}
