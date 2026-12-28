// SPDX-License-Identifier: MIT OR Apache-2.0
// Tessellation: where a patch's vertices are, its triangles, what vertex functions get from control points and patches, and patches
// drawn directly, by buffers and by commands encoded ahead. On macOS's device and Finch's; the first line differs. Every index stays inside its buffer.
#import <Metal/Metal.h>

static id<MTLDevice> dev;
static id<MTLCommandQueue> queue;
static id<MTLLibrary> shaders;
enum { Side = 24, Most = 60000 };

static NSString *const source =
    @"#include <metal_stdlib>\n#include <metal_command_buffer>\n#include <metal_tessellation>\nusing namespace metal;\n"
     "constant bool extra [[function_constant(0)]];\n"
     "struct Out { atomic_uint count; uint pad[3]; float4 at[1]; };\n"
     "static void put(device Out &o, float4 v) { uint i = atomic_fetch_add_explicit(&o.count, 1, memory_order_relaxed); if (i < 60000) o.at[i] = v; }\n"
     // Only where the vertices are.
     "[[patch(quad)]] vertex void quads(float2 uv [[position_in_patch]], uint id [[patch_id]], uint n [[instance_id]], device Out &o [[buffer(0)]]) { put(o, float4(uv, id, n)); }\n"
     "[[patch(triangle)]] vertex void triangles(float3 uv [[position_in_patch]], ushort id [[patch_id]], ushort n [[instance_id]], device Out &o [[buffer(0)]]) { put(o, float4(uv, id + 100 * n)); }\n"
     // What comes with control points and patches.
     "struct Point { float2 at [[attribute(0)]]; ushort2 more [[attribute(1)]]; };\n"
     "struct Patch { float4 color [[attribute(2)]]; int number [[attribute(3)]]; patch_control_point<Point> points; };\n"
     "[[patch(quad, 4)]] vertex void fetched(Patch p [[stage_in]], float2 uv [[position_in_patch]], uint id [[patch_id]], uint n [[instance_id]], uint base [[base_instance]], device Out &o [[buffer(0)]]) {\n"
     "    if (all(uv == 0)) for (uint i = 0; i < p.points.size(); i++) { put(o, float4(id * 100 + i, p.points[i].at, p.points[i].more.y)); }\n"
     "    if (all(uv == 1)) { put(o, float4(1000 + id, p.color.xy, p.number)); put(o, float4(2000 + id, n, base, p.points.size())); } }\n"
     "[[patch(triangle, 3)]] vertex void direct(patch_control_point<Point> p [[stage_in]], float3 uv [[position_in_patch]], uint id [[patch_id]], device Out &o [[buffer(0)]]) {\n"
     "    put(o, float4(p[0].at * uv.x + p[1].at * uv.y + p[2].at * uv.z, p[id % 3].more.x, id)); }\n"
     "struct Some { float2 at [[attribute(0)]]; float2 other [[attribute(5), function_constant(extra)]]; };\n"
     "[[patch(quad, 1)]] vertex void maybe(patch_control_point<Some> p [[stage_in]], device Out &o [[buffer(0)]]) { put(o, float4(p[0].at, extra ? p[0].other.x : -1, 0)); }\n"
     // Drawn.
     "struct V { float4 at [[position]]; float2 uv; uint which [[flat]]; };\n"
     "struct F { float4 at [[position]]; float2 uv; uint which [[flat]]; };\n"
     "[[patch(quad, 4)]] vertex V drawnQuad(patch_control_point<Point> p [[stage_in]], float2 uv [[position_in_patch]], uint id [[patch_id]], uint n [[instance_id]]) {\n"
     "    V v; v.at = float4(mix(mix(p[0].at, p[1].at, uv.x), mix(p[2].at, p[3].at, uv.x), uv.y) / 12 - 1, .5, 1); v.at.y = -v.at.y; v.uv = uv;\n"
     "    v.which = uint(uv.x * 40 + .5) + uint(uv.y * 40 + .5) * 50 + id * 3000 + n * 10000; return v; }\n"
     "[[patch(triangle, 3)]] vertex V drawnTriangle(patch_control_point<Point> p [[stage_in]], float3 uv [[position_in_patch]], uint id [[patch_id]], uint n [[instance_id]]) {\n"
     "    V v; v.at = float4((p[0].at * uv.x + p[1].at * uv.y + p[2].at * uv.z) / 12 - 1, .5, 1); v.at.y = -v.at.y; v.uv = uv.xy;\n"
     "    v.which = uint(uv.x * 40 + .5) + uint(uv.y * 40 + .5) * 50 + id * 3000 + n * 10000; return v; }\n"
     "fragment uint corner(F f [[stage_in]]) { return f.which; }\n"
     "fragment uint faces(F f [[stage_in]], bool front [[front_facing]]) { return front ? 1 : 2; }\n"
     "fragment uint counted(F f [[stage_in]], uint i [[primitive_id]]) { return i + 1; }\n"
     "fragment uint between(F f [[stage_in]]) { return uint(f.uv.x * 64 + .25) * 100 + uint(f.uv.y * 64 + .25) + 1; }\n"
     // What kernels encode with.
     "struct R { command_buffer to [[id(0)]]; };\n"
     "kernel void encodes(device R &r [[buffer(0)]], const device MTLQuadTessellationFactorsHalf *f [[buffer(1)]], const device uint *patches [[buffer(2)]], const device uint *points [[buffer(3)]], uint i [[thread_position_in_grid]]) {\n"
     "    render_command c(r.to, i); c.reset();\n"
     "    if (i == 0) c.draw_patches(4, 0, 2, (const device uint *)nullptr, 1, 0, f);\n"
     "    if (i == 1) c.draw_patches(4, 1, 2, patches, 2, 1, (const device MTLQuadTessellationFactorsHalf *)((const device half *)f + 6), 24, 1);\n"
     "    if (i == 2) c.draw_indexed_patches(4, 0, 2, (const device uint *)nullptr, points, 1, 0, f); }\n"
     "kernel void fills(device MTLTriangleTessellationFactorsHalf *t [[buffer(0)]]) { t[0].edgeTessellationFactor[0] = 2; t[0].edgeTessellationFactor[1] = 3; t[0].edgeTessellationFactor[2] = 4; t[0].insideTessellationFactor = 5; }\n";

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
typedef struct { MTLTessellationPartitionMode mode; int most; MTLTessellationFactorStepFunction step; MTLWinding winding; BOOL scales; MTLTessellationControlPointIndexType index; } How;
static const How plain = {MTLTessellationPartitionModeInteger, 16, MTLTessellationFactorStepFunctionPerPatch, MTLWindingClockwise, NO, MTLTessellationControlPointIndexTypeNone};

static MTLVertexDescriptor *
layout(MTLVertexStepFunction patches)
{
    MTLVertexDescriptor *v = [MTLVertexDescriptor vertexDescriptor];
    static const struct { int i, buffer, offset; MTLVertexFormat format; } all[] = {
        {0, 1, 0, MTLVertexFormatFloat2}, {1, 1, 8, MTLVertexFormatUShort2}, {2, 2, 0, MTLVertexFormatUChar4Normalized}, {3, 2, 4, MTLVertexFormatInt}};
    for (int k = 0; k < 4; k++) v.attributes[all[k].i].bufferIndex = (NSUInteger)all[k].buffer, v.attributes[all[k].i].offset = (NSUInteger)all[k].offset, v.attributes[all[k].i].format = all[k].format;
    v.layouts[1].stride = 12, v.layouts[1].stepFunction = MTLVertexStepFunctionPerPatchControlPoint;
    v.layouts[2].stride = 8, v.layouts[2].stepFunction = patches;
    if (patches == MTLVertexStepFunctionConstant) v.layouts[2].stepRate = 0;
    return v;
}
static id<MTLRenderPipelineState>
pipeline(NSString *vertex, NSString *fragment, MTLVertexDescriptor *v, How how, BOOL ahead, MTLRenderPipelineReflection **reflection)
{
    NSError *error = nil;
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    MTLFunctionConstantValues *values = [MTLFunctionConstantValues new];
    [values setConstantValue:&(BOOL){NO} type:MTLDataTypeBool atIndex:0];
    d.vertexFunction = [shaders newFunctionWithName:vertex constantValues:values error:&error], d.fragmentFunction = fragment ? [shaders newFunctionWithName:fragment] : nil, d.vertexDescriptor = v;
    if (!d.vertexFunction) printf("no function: %s\n", error.localizedDescription.UTF8String);
    d.rasterizationEnabled = fragment != nil, d.supportIndirectCommandBuffers = ahead;
    if (fragment) d.colorAttachments[0].pixelFormat = MTLPixelFormatR32Uint, d.inputPrimitiveTopology = MTLPrimitiveTopologyClassTriangle;
    d.tessellationPartitionMode = how.mode, d.maxTessellationFactor = (NSUInteger)how.most, d.tessellationFactorStepFunction = how.step, d.tessellationOutputWindingOrder = how.winding;
    d.tessellationFactorScaleEnabled = how.scales, d.tessellationControlPointIndexType = how.index;
    id<MTLRenderPipelineState> p = [dev newRenderPipelineStateWithDescriptor:d options:reflection ? MTLPipelineOptionArgumentInfo : 0 reflection:reflection error:&error];
    if (!p) printf("no pipeline %s: %s\n", vertex.UTF8String, error.localizedDescription.UTF8String);
    return p;
}
static id<MTLBuffer>
factors(int each, int n, const float *f)                    // (n lots of them, side by side)
{
    __fp16 h[96];
    for (int i = 0; i < each * n; i++) h[i] = (__fp16)f[i];
    return bytes(h, sizeof(__fp16) * (size_t)(each * n));
}
static id<MTLBuffer> room(void) { return [dev newBufferWithLength:16 + 16 * Most options:0]; }
static int compare(const void *a, const void *b) { for (int i = 0; i < 4; i++) { float x = ((const float *)a)[i], y = ((const float *)b)[i]; if (x != y) return x < y ? -1 : 1; } return 0; }
// All that was put there, in order: every one, once and with how often, or a number for all of them.
static void
list(const char *what, id<MTLBuffer> b, BOOL whole)
{
    uint32_t n = *(uint32_t *)b.contents, distinct = 0;
    float(*v)[4] = (void *)((char *)b.contents + 16);
    if (n > Most) n = Most;
    qsort(v, n, 16, compare);
    uint64_t hash = 1469598103934665603u;
    for (uint32_t i = 0; i < n; i++) {
        distinct += !i || compare(v[i], v[i - 1]);
        if (i && !compare(v[i], v[i - 1])) continue;
        for (int k = 0; k < 4; k++) { uint32_t u; v[i][k] += 0; memcpy(&u, &v[i][k], 4); hash = (hash ^ u) * 1099511628211u; }
    }
    printf("%s: %u, %u of them different, %016llx\n", what, n, distinct, hash);
    for (uint32_t i = 0; whole && i < n; i++) if (!i || compare(v[i], v[i - 1])) printf("    %.9g %.9g %.9g %.9g\n", v[i][0], v[i][1], v[i][2], v[i][3]);
}
static id<MTLTexture>
target(void)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR32Uint width:Side height:Side mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget, d.storageMode = MTLStorageModeShared;
    return [dev newTextureWithDescriptor:d];
}
static void
show(const char *what, id<MTLTexture> t)
{
    uint32_t v[Side][Side];
    [t getBytes:v bytesPerRow:sizeof v[0] fromRegion:MTLRegionMake2D(0, 0, Side, Side) mipmapLevel:0];
    printf("%s\n", what);
    for (int y = 0; y < Side; y++) {
        for (int x = 0; x < Side; x++) printf(" %u", v[y][x]);
        puts("");
    }
}
static id<MTLTexture>
draw(id<MTLTexture> t, void (^with)(id<MTLRenderCommandEncoder>))
{
    MTLRenderPassDescriptor *d = [MTLRenderPassDescriptor renderPassDescriptor];
    if (t) d.colorAttachments[0].texture = t, d.colorAttachments[0].loadAction = MTLLoadActionClear, d.colorAttachments[0].storeAction = MTLStoreActionStore;
    else d.renderTargetWidth = d.renderTargetHeight = 16, d.defaultRasterSampleCount = 1;
    id<MTLCommandBuffer> c = [queue commandBuffer];
    id<MTLRenderCommandEncoder> e = [c renderCommandEncoderWithDescriptor:d];
    with(e);
    [e endEncoding];
    run(c);
    return t;
}

/* --- where the vertices are --- */

static void
places(void)
{
    static const float quads[][6] = {{1, 1, 1, 1, 1, 1}, {2, 2, 2, 2, 2, 2}, {3, 3, 3, 3, 3, 3}, {3, 1, 2, 4, 5, 2}, {1, 1, 1, 1, 4, 3}, {5, 6, 7, 8, 1, 1}, {1.5, 2.5, 3.5, 4.5, 5.5, 6.5}, {.25, 3, 3, 3, 3, 3},
                                     {0, 3, 3, 3, 3, 3}, {3, 3, -1, 3, 3, 3}, {3, NAN, 3, 3, 3, 3}, {3, 3, 3, 3, NAN, 0}, {40, 41.5, 3, 100, 17, 64}, {16, 15.5, 14, 13, 12.25, 11}, {INFINITY, 1, 1, 1, 1, 1}, {1.001f, 1, 1, 1, 1, 1}};
    static const float triangles[][4] = {{1, 1, 1, 1}, {2, 2, 2, 2}, {3, 3, 3, 3}, {3, 1, 2, 5}, {1, 1, 1, 4}, {5, 6, 7, 1}, {1.5, 2.5, 3.5, 4.5}, {.25, 3, 3, 3}, {0, 3, 3, 3}, {3, 3, -1, 3}, {3, NAN, 3, 3}, {3, 3, 3, NAN},
                                         {40, 41.5, 3, 17}, {16, 15.5, 14, 12.25}, {INFINITY, 1, 1, 1}, {1.001f, 1, 1, 1}};
    static const struct { MTLTessellationPartitionMode mode; int most; const char *name; } modes[] = {
        {MTLTessellationPartitionModePow2, 16, "powers of two"}, {MTLTessellationPartitionModePow2, 64, "powers of two to 64"}, {MTLTessellationPartitionModeInteger, 16, "whole"}, {MTLTessellationPartitionModeInteger, 5, "whole to 5"},
        {MTLTessellationPartitionModeFractionalOdd, 16, "odd"}, {MTLTessellationPartitionModeFractionalOdd, 64, "odd to 64"}, {MTLTessellationPartitionModeFractionalEven, 16, "even"}, {MTLTessellationPartitionModeFractionalEven, 64, "even to 64"}};
    for (int kind = 0; kind < 2; kind++)
        for (size_t m = 0; m < sizeof modes / sizeof *modes; m++) {
            How how = plain;
            how.mode = modes[m].mode, how.most = modes[m].most;
            id<MTLRenderPipelineState> p = pipeline(kind ? @"triangles" : @"quads", nil, nil, how, NO, nil);
            for (int i = 0; p && i < 16; i++) {
                id<MTLBuffer> out = room();
                draw(nil, ^(id<MTLRenderCommandEncoder> e) {
                    [e setRenderPipelineState:p];
                    [e setVertexBuffer:out offset:0 atIndex:0];
                    [e setTessellationFactorBuffer:factors(kind ? 4 : 6, 1, kind ? triangles[i] : quads[i]) offset:0 instanceStride:0];
                    [e drawPatches:0 patchStart:0 patchCount:1 patchIndexBuffer:nil patchIndexBufferOffset:0 instanceCount:1 baseInstance:0];
                });
                list([NSString stringWithFormat:@"%s, %s, %d", kind ? "triangle" : "quad", modes[m].name, i].UTF8String, out, i == 3 && !(m & 1));
            }
        }
}

/* --- which factors, control points and patches --- */

static id<MTLBuffer> points, patches, patchIndices, few, many;
static void
resources(void)
{
    struct { float at[2]; uint16_t more[2]; } a[64];
    struct { uint8_t color[4]; int32_t number; } b[16];
    for (int i = 0; i < 64; i++) a[i].at[0] = (float)((i & 1) * 11 + i / 4 % 2 * 12), a[i].at[1] = (float)((i >> 1 & 1) * 11 + i / 8 % 2 * 12), a[i].more[0] = (uint16_t)i, a[i].more[1] = (uint16_t)(i * i);
    for (int i = 0; i < 16; i++) b[i].color[0] = (uint8_t)(i * 17), b[i].color[1] = (uint8_t)(255 - i * 17), b[i].color[2] = b[i].color[3] = 0, b[i].number = -i;
    const uint32_t which[] = {3, 0, 2, 1, 1, 0}, wide[] = {4, 5, 6, 7, 0, 1, 2, 3, 12, 13, 14, 15, 8, 10, 9, 11, 9, 8, 7, 6};
    uint16_t narrow[20];
    for (int i = 0; i < 20; i++) narrow[i] = (uint16_t)wide[i];
    points = bytes(a, sizeof a), patches = bytes(b, sizeof b), patchIndices = bytes(which, sizeof which), few = bytes(narrow, sizeof narrow), many = bytes(wide, sizeof wide);
}
static void
fetches(void)
{
    typedef void (^Draw)(id<MTLRenderCommandEncoder>);
    void (^with)(const char *, NSString *, How, MTLVertexStepFunction, id<MTLBuffer>, NSUInteger, Draw) = ^(const char *what, NSString *f, How how, MTLVertexStepFunction step, id<MTLBuffer> given, NSUInteger stride, Draw go) {
        id<MTLRenderPipelineState> p = pipeline(f, nil, layout(step), how, NO, nil);
        id<MTLBuffer> out = room();
        if (!p) return;
        draw(nil, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:p];
            [e setVertexBuffer:out offset:0 atIndex:0], [e setVertexBuffer:points offset:0 atIndex:1], [e setVertexBuffer:patches offset:0 atIndex:2];
            [e setTessellationFactorBuffer:given offset:0 instanceStride:stride];
            go(e);
        });
        list(what, out, YES);
    };
    static const float ones[6 * 16] = {[0 ... 95] = 1};
    id<MTLBuffer> one = factors(6, 16, ones);
    with("one patch", @"fetched", plain, MTLVertexStepFunctionPerPatch, one, 0, ^(id<MTLRenderCommandEncoder> e) { [e drawPatches:4 patchStart:0 patchCount:1 patchIndexBuffer:nil patchIndexBufferOffset:0 instanceCount:1 baseInstance:0]; });
    with("from the third, twice", @"fetched", plain, MTLVertexStepFunctionPerPatch, one, 0, ^(id<MTLRenderCommandEncoder> e) { [e drawPatches:4 patchStart:2 patchCount:2 patchIndexBuffer:nil patchIndexBufferOffset:0 instanceCount:2 baseInstance:3]; });
    with("chosen", @"fetched", plain, MTLVertexStepFunctionPerPatch, one, 0, ^(id<MTLRenderCommandEncoder> e) { [e drawPatches:4 patchStart:1 patchCount:2 patchIndexBuffer:patchIndices patchIndexBufferOffset:4 instanceCount:1 baseInstance:0]; });
    with("per instance", @"fetched", plain, MTLVertexStepFunctionPerInstance, one, 0, ^(id<MTLRenderCommandEncoder> e) { [e drawPatches:4 patchStart:0 patchCount:2 patchIndexBuffer:nil patchIndexBufferOffset:0 instanceCount:2 baseInstance:3]; });
    with("one for all", @"fetched", plain, MTLVertexStepFunctionConstant, one, 0, ^(id<MTLRenderCommandEncoder> e) { [e drawPatches:4 patchStart:1 patchCount:2 patchIndexBuffer:nil patchIndexBufferOffset:0 instanceCount:2 baseInstance:3]; });
    How indexed = plain;
    indexed.index = MTLTessellationControlPointIndexTypeUInt16;
    with("16-bit points", @"fetched", indexed, MTLVertexStepFunctionPerPatch, one, 0, ^(id<MTLRenderCommandEncoder> e) {
        [e drawIndexedPatches:4 patchStart:1 patchCount:2 patchIndexBuffer:nil patchIndexBufferOffset:0 controlPointIndexBuffer:few controlPointIndexBufferOffset:8 instanceCount:1 baseInstance:0];
    });
    indexed.index = MTLTessellationControlPointIndexTypeUInt32;
    with("32-bit points", @"fetched", indexed, MTLVertexStepFunctionPerPatch, one, 0, ^(id<MTLRenderCommandEncoder> e) {
        [e drawIndexedPatches:4 patchStart:0 patchCount:2 patchIndexBuffer:patchIndices patchIndexBufferOffset:4 controlPointIndexBuffer:many controlPointIndexBufferOffset:0 instanceCount:2 baseInstance:1];
    });
    static const MTLDrawPatchIndirectArguments in[2] = {{9, 9, 9, 9}, {2, 2, 1, 5}};
    id<MTLBuffer> said = bytes(in, sizeof in);
    with("said by a buffer", @"fetched", plain, MTLVertexStepFunctionPerPatch, one, 0, ^(id<MTLRenderCommandEncoder> e) {
        [e drawPatches:4 patchIndexBuffer:nil patchIndexBufferOffset:0 indirectBuffer:said indirectBufferOffset:16];
    });
    with("points too", @"fetched", indexed, MTLVertexStepFunctionPerPatch, one, 0, ^(id<MTLRenderCommandEncoder> e) {
        [e drawIndexedPatches:4 patchIndexBuffer:patchIndices patchIndexBufferOffset:0 controlPointIndexBuffer:many controlPointIndexBufferOffset:0 indirectBuffer:said indirectBufferOffset:16];
    });
    with("triangles", @"direct", plain, MTLVertexStepFunctionPerPatch, one, 0, ^(id<MTLRenderCommandEncoder> e) { [e drawPatches:3 patchStart:1 patchCount:4 patchIndexBuffer:nil patchIndexBufferOffset:0 instanceCount:1 baseInstance:0]; });

    with("one point, and none", @"maybe", plain, MTLVertexStepFunctionPerPatch, one, 0, ^(id<MTLRenderCommandEncoder> e) { [e drawPatches:1 patchStart:1 patchCount:2 patchIndexBuffer:nil patchIndexBufferOffset:0 instanceCount:1 baseInstance:0]; });

    // Factors: which are whose shows in how many vertices each patch and instance has.
    float each[6 * 16];
    for (int i = 0; i < 96; i++) each[i] = (float)(i / 6 + 1);
    static const struct { MTLTessellationFactorStepFunction step; const char *name; int stride; } steps[] = {
        {MTLTessellationFactorStepFunctionConstant, "factors for all", 0}, {MTLTessellationFactorStepFunctionPerPatch, "factors a patch", 0}, {MTLTessellationFactorStepFunctionPerPatch, "factors a patch, with a stride", 48},
        {MTLTessellationFactorStepFunctionPerInstance, "factors an instance", 24}, {MTLTessellationFactorStepFunctionPerPatchAndPerInstance, "factors for both", 48}};
    for (size_t k = 0; k < 5; k++)
        for (int chosen = 0; chosen < 2; chosen++)
            for (int scaled = 0; scaled < 2; scaled++) {
                How how = plain;
                how.step = steps[k].step, how.scales = scaled != 0;
                with([NSString stringWithFormat:@"%s%s%s", steps[k].name, chosen ? ", chosen" : "", scaled ? ", scaled" : ""].UTF8String, @"quads", how, MTLVertexStepFunctionPerPatch, factors(6, 16, each), (NSUInteger)steps[k].stride,
                     ^(id<MTLRenderCommandEncoder> e) {
                         [e setTessellationFactorScale:1.5f];
                         [e drawPatches:0 patchStart:1 patchCount:2 patchIndexBuffer:chosen ? patchIndices : nil patchIndexBufferOffset:0 instanceCount:2 baseInstance:1];
                     });
            }
    static const float odd[] = {1, .4f, 2, 3, 4, 40, 0, 1, 1, 1, 1, 1};
    static const float scales[] = {1, .5f, .1f, 3, 0, -1, NAN};
    for (int i = 0; i < 7; i++) {
        How how = plain;
        how.scales = YES, how.mode = MTLTessellationPartitionModeFractionalEven;
        with([NSString stringWithFormat:@"scaled by %g", scales[i]].UTF8String, @"quads", how, MTLVertexStepFunctionPerPatch, factors(6, 2, odd), 0, ^(id<MTLRenderCommandEncoder> e) {
            [e setTessellationFactorScale:scales[i]];
            [e drawPatches:0 patchStart:0 patchCount:2 patchIndexBuffer:nil patchIndexBufferOffset:0 instanceCount:1 baseInstance:0];
        });
    }
}

/* --- triangles --- */

static void
pictures(void)
{
    static const float quads[][6] = {{1, 1, 1, 1, 1, 1}, {2, 2, 2, 2, 2, 2}, {3, 3, 3, 3, 3, 3}, {3, 1, 2, 4, 5, 2}, {5, 2, 3, 6, 6, 3}, {4, 4, 4, 4, 4, 4}, {1, 1, 1, 1, 4, 5}, {6, 7, 5, 8, 1, 1}};
    static const float triangles[][4] = {{1, 1, 1, 1}, {2, 2, 2, 2}, {3, 3, 3, 3}, {3, 1, 2, 5}, {5, 2, 3, 6}, {4, 4, 4, 4}, {1, 1, 1, 4}, {6, 7, 5, 1}};
    static NSString *const looks[] = {@"corner", @"faces", @"counted", @"between"};
    for (int kind = 0; kind < 2; kind++)
        for (int mode = 1; mode < 4; mode++)
            for (int winding = 0; winding < 2; winding++)
                for (int look = 0; look < 4; look++) {
                    if (winding && look > 1) continue;
                    How how = plain;
                    how.mode = (MTLTessellationPartitionMode)mode, how.winding = (MTLWinding)winding;
                    id<MTLRenderPipelineState> p = pipeline(kind ? @"drawnTriangle" : @"drawnQuad", looks[look], layout(MTLVertexStepFunctionPerPatch), how, NO, nil);
                    for (int i = 0; p && i < 8; i++) {
                        if (look && i != 3) continue;
                        id<MTLTexture> t = draw(target(), ^(id<MTLRenderCommandEncoder> e) {
                            [e setRenderPipelineState:p];
                            // (one patch over all of it, but for a line on two sides)
                            const struct { float at[2]; uint16_t more[2]; } a[2][4] = {{{{0, 0}, {0}}, {{23, 0}, {0}}, {{0, 23}, {0}}, {{23, 23}, {0}}}, {{{0, 0}, {0}}, {{23, 1}, {0}}, {{1, 23}, {0}}}};
                            [e setVertexBytes:a[kind] length:sizeof a[0] atIndex:1];
                            [e setTessellationFactorBuffer:factors(kind ? 4 : 6, 1, kind ? triangles[i] : quads[i]) offset:0 instanceStride:0];
                            [e drawPatches:kind ? 3 : 4 patchStart:0 patchCount:1 patchIndexBuffer:nil patchIndexBufferOffset:0 instanceCount:1 baseInstance:0];
                        });
                        show([NSString stringWithFormat:@"%s, mode %d, winding %d, %@, %d", kind ? "triangle" : "quad", mode, winding, looks[look], i].UTF8String, t);
                    }
                }
    // Several, with what an encoder's state does to them.
    static const float two[12] = {2, 2, 2, 2, 2, 2, 3, 3, 3, 3, 3, 3};
    for (int way = 0; way < 6; way++) {
        id<MTLRenderPipelineState> p = pipeline(@"drawnQuad", way > 3 ? @"counted" : @"corner", layout(MTLVertexStepFunctionPerPatch), plain, NO, nil);
        id<MTLTexture> t = draw(target(), ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:p];
            [e setVertexBuffer:points offset:0 atIndex:1];
            [e setTessellationFactorBuffer:factors(6, 2, two) offset:0 instanceStride:0];
            if (way == 1) [e setTriangleFillMode:MTLTriangleFillModeLines];
            if (way == 2) [e setCullMode:MTLCullModeBack];
            if (way == 3) [e setCullMode:MTLCullModeFront];
            [e drawPatches:4 patchStart:way == 5 patchCount:way == 5 ? 1 : 2 patchIndexBuffer:nil patchIndexBufferOffset:0 instanceCount:way == 5 ? 2 : 1 baseInstance:0];
        });
        show([NSString stringWithFormat:@"two patches, %d", way].UTF8String, t);
    }
}

/* --- encoded ahead --- */

static void
ahead(void)
{
    How how[2] = {plain, plain};
    how[1].index = MTLTessellationControlPointIndexTypeUInt32;
    float f[6 * 16];
    for (int i = 0; i < 96; i++) f[i] = (float)(i / 6 % 4 + 1);
    id<MTLBuffer> given = factors(6, 16, f);
    MTLIndirectCommandBufferDescriptor *d = [MTLIndirectCommandBufferDescriptor new];
    d.commandTypes = MTLIndirectCommandTypeDrawPatches | MTLIndirectCommandTypeDrawIndexedPatches, d.inheritPipelineState = d.inheritBuffers = YES;
    for (int by = 0; by < 2; by++) {
        id<MTLIndirectCommandBuffer> b = [dev newIndirectCommandBufferWithDescriptor:d maxCommandCount:3 options:0];
        if (!b) { puts("no indirect command buffer"); return; }
        [b resetWithRange:NSMakeRange(0, 3)];
        if (!by) {
            [[b indirectRenderCommandAtIndex:0] drawPatches:4 patchStart:0 patchCount:2 patchIndexBuffer:nil patchIndexBufferOffset:0 instanceCount:1 baseInstance:0 tessellationFactorBuffer:given tessellationFactorBufferOffset:0 tessellationFactorBufferInstanceStride:0];
            [[b indirectRenderCommandAtIndex:1] drawPatches:4 patchStart:1 patchCount:2 patchIndexBuffer:patchIndices patchIndexBufferOffset:0 instanceCount:2 baseInstance:1 tessellationFactorBuffer:given tessellationFactorBufferOffset:12
                                     tessellationFactorBufferInstanceStride:24];
            [[b indirectRenderCommandAtIndex:2] drawIndexedPatches:4 patchStart:0 patchCount:2 patchIndexBuffer:nil patchIndexBufferOffset:0 controlPointIndexBuffer:many controlPointIndexBufferOffset:0 instanceCount:1 baseInstance:0
                                          tessellationFactorBuffer:given tessellationFactorBufferOffset:0 tessellationFactorBufferInstanceStride:0];
        } else {
            id<MTLFunction> fn = [shaders newFunctionWithName:@"encodes"];
            id<MTLComputePipelineState> k = fn ? [dev newComputePipelineStateWithFunction:fn error:nil] : nil;
            if (!k) { puts("no kernel"); return; }
            id<MTLArgumentEncoder> a = [fn newArgumentEncoderWithBufferIndex:0];
            id<MTLBuffer> r = [dev newBufferWithLength:a.encodedLength options:0];
            [a setArgumentBuffer:r offset:0], [a setIndirectCommandBuffer:b atIndex:0];
            id<MTLCommandBuffer> c = [queue commandBuffer];
            id<MTLComputeCommandEncoder> e = [c computeCommandEncoder];
            [e setComputePipelineState:k], [e useResource:b usage:MTLResourceUsageWrite];
            [e setBuffer:r offset:0 atIndex:0], [e setBuffer:given offset:0 atIndex:1], [e setBuffer:patchIndices offset:0 atIndex:2], [e setBuffer:many offset:0 atIndex:3];
            [e dispatchThreads:MTLSizeMake(3, 1, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)];
            [e endEncoding];
            run(c);
        }
        for (NSUInteger i = 0; i < 3; i++)
            for (int drawn = 0; drawn < 2; drawn++) {
                id<MTLRenderPipelineState> p = pipeline(drawn ? @"drawnQuad" : @"fetched", drawn ? @"corner" : nil, layout(MTLVertexStepFunctionPerPatch), how[i == 2], YES, nil);
                if (!p) continue;
                id<MTLBuffer> out = room();
                id<MTLTexture> t = draw(drawn ? target() : nil, ^(id<MTLRenderCommandEncoder> e) {
                    [e setRenderPipelineState:p];
                    [e setVertexBuffer:out offset:0 atIndex:0], [e setVertexBuffer:points offset:0 atIndex:1], [e setVertexBuffer:patches offset:0 atIndex:2];
                    for (id<MTLResource> x in @[given, patchIndices, many]) [e useResource:x usage:MTLResourceUsageRead stages:MTLRenderStageVertex];
                    [e executeCommandsInBuffer:b withRange:NSMakeRange(i, 1)];
                });
                NSString *what = [NSString stringWithFormat:@"ahead by %s, %lu", by ? "a kernel" : "the CPU", (unsigned long)i];
                if (drawn) show(what.UTF8String, t); else list(what.UTF8String, out, YES);
            }
    }
    id<MTLComputePipelineState> k = [dev newComputePipelineStateWithFunction:[shaders newFunctionWithName:@"fills"] error:nil];
    id<MTLBuffer> t = [dev newBufferWithLength:8 options:0];
    id<MTLCommandBuffer> c = [queue commandBuffer];
    id<MTLComputeCommandEncoder> e = [c computeCommandEncoder];
    [e setComputePipelineState:k], [e setBuffer:t offset:0 atIndex:0], [e dispatchThreads:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)], [e endEncoding];
    run(c);
    const __fp16 *h = t.contents;
    printf("a kernel's factors: %g %g %g %g\n", (double)h[0], (double)h[1], (double)h[2], (double)h[3]);
}

/* --- what's said of functions, and what's refused --- */

static void
said(void)
{
    for (NSString *name in @[@"quads", @"triangles", @"fetched", @"direct", @"drawnQuad", @"corner", @"encodes"]) {
        id<MTLFunction> f = [shaders newFunctionWithName:name];
        printf("%s: type %lu, patch %lu of %ld\n", name.UTF8String, (unsigned long)f.functionType, (unsigned long)f.patchType, (long)f.patchControlPointCount);
        for (MTLVertexAttribute *a in f.vertexAttributes)
            printf("  vertex %s %lu type %lu active %d patch %d point %d\n", a.name.UTF8String, (unsigned long)a.attributeIndex, (unsigned long)a.attributeType, a.active, a.patchData, a.patchControlPointData);
        for (MTLAttribute *a in f.stageInputAttributes)
            printf("  input %s %lu type %lu active %d patch %d point %d\n", a.name.UTF8String, (unsigned long)a.attributeIndex, (unsigned long)a.attributeType, a.active, a.patchData, a.patchControlPointData);
    }
    MTLRenderPipelineReflection *r = nil;
    pipeline(@"fetched", nil, layout(MTLVertexStepFunctionPerPatch), plain, NO, &r);
    for (id<MTLBinding> b in r.vertexBindings) printf("  binding %s %lu type %ld used %d argument %d\n", b.name.UTF8String, (unsigned long)b.index, (long)b.type, b.used, b.argument);
    puts("refused:");
    pipeline(@"fetched", nil, nil, plain, NO, nil);
    MTLVertexDescriptor *v = layout(MTLVertexStepFunctionPerPatch);
    v.attributes[2].format = MTLVertexFormatInvalid;
    pipeline(@"fetched", nil, v, plain, NO, nil);
    v = layout(MTLVertexStepFunctionPerPatch);
    v.attributes[1].format = MTLVertexFormatInvalid;
    pipeline(@"fetched", nil, v, plain, NO, nil);
}

int
main(void)
{
    @autoreleasepool {
        setenv("FINCH_METAL_SOFTWARE", "1", 1);
        dev = MTLCreateSystemDefaultDevice();
        printf("device: %s\n", dev.name.UTF8String);
        queue = [dev newCommandQueue];
        NSError *error = nil;
        if (!(shaders = [dev newLibraryWithSource:source options:nil error:&error])) return printf("no library: %s\n", error.localizedDescription.UTF8String), 1;
        resources();
        said();
        places();
        fetches();
        pictures();
        ahead();
    }
    return 0;
}
