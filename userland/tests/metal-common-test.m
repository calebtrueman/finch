// SPDX-License-Identifier: MIT OR Apache-2.0
// What Apple's feature table lists for the family Common1 and no other test looks at: sample positions, anisotropic
// filters, 16-bit coordinates, store actions decided late, copies between multisample textures, uniform values.
// (docs/design/METAL.md says which test has the rest.) On macOS's device and Finch's; the first line differs.
#import <Metal/Metal.h>
#import <dlfcn.h>

static id<MTLDevice> dev;
static id<MTLCommandQueue> queue;
static id<MTLLibrary> shaders;

static NSString *const source =
    @"#include <metal_stdlib>\nusing namespace metal;\n"
     "struct V { float4 at [[position]]; float size [[point_size]]; float2 mid; float2 centre [[centroid_perspective]]; };\n"
     "vertex V corners(uint i [[vertex_id]], constant float3 *p [[buffer(0)]]) { V v; v.at = float4(p[i].xy / 4 - 1, p[i].z, 1); v.size = 5; v.mid = v.centre = p[i].xy; return v; }\n"
     "struct S { float2 at [[user(at), sample_perspective]]; };\n"
     "vertex V whole(uint i [[vertex_id]]) { V v; float2 c = float2(i & 1, i >> 1) * 2; v.at = float4(c * 2 - 1, 0.5, 1); v.size = 1; v.mid = v.centre = c; return v; }\n"
     "fragment float4 inside(V v [[stage_in]]) { return float4(v.mid, v.centre); }\n"
     "struct W { float4 at [[position]]; float2 mid [[sample_perspective]]; };\n"
     "fragment float4 samples(W w [[stage_in]], uint i [[sample_id]]) { return float4(w.mid, get_sample_position(i)); }\n"
     "kernel void look(texture2d_ms<float> t [[texture(0)]], device float4 *out [[buffer(0)]], uint3 at [[thread_position_in_grid]]) { out[(at.y * 8 + at.x) * 4 + at.z] = t.read(at.xy, at.z); }\n"
     "kernel void deep(depth2d_ms<float> t [[texture(0)]], device float4 *out [[buffer(0)]], uint3 at [[thread_position_in_grid]]) { out[(at.y * 8 + at.x) * 4 + at.z] = t.read(at.xy, at.z); }\n"
     "kernel void one(texture2d<float> t [[texture(0)]], device float4 *out [[buffer(0)]], uint2 at [[thread_position_in_grid]]) { out[(at.y * 8 + at.x) * 4] = t.read(at); }\n"
     "kernel void slope(texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]], constant float4 *g [[buffer(1)]], device float4 *out [[buffer(0)]], uint i [[thread_position_in_grid]]) {\n"
     "    out[i] = t.sample(s, float2(0.37, 0.61), gradient2d(g[i].xy, g[i].zw)); }\n"
     "kernel void narrow(texture2d<float> t [[texture(0)]], texture2d_array<float, access::write> w [[texture(1)]], device float4 *out [[buffer(0)]], ushort2 at [[thread_position_in_grid]]) {\n"
     "    out[at.y * 8 + at.x] = t.read(at) + t.read(ushort2(7 - at.x, at.y), ushort(0)); w.write(t.read(at) * 2, at, ushort(1)); }\n"
     "kernel void even(device int *out [[buffer(0)]], constant int *in [[buffer(1)]], uint i [[thread_position_in_grid]]) {\n"
     "    uniform<int> a = make_uniform(in[0]); uniform<int> b = a + a; const uniform<int> c = b * a; out[i] = in[c] + b; }\n";

static id<MTLComputePipelineState>
kernel(NSString *name)
{
    NSError *error = nil;
    id<MTLComputePipelineState> s = [dev newComputePipelineStateWithFunction:[shaders newFunctionWithName:name] error:&error];
    if (!s) printf("no pipeline %s: %s\n", name.UTF8String, error.localizedDescription.UTF8String);
    return s;
}
static id<MTLTexture>
texture(MTLPixelFormat f, NSUInteger samples, MTLTextureUsage usage)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:f width:8 height:8 mipmapped:NO];
    if (samples > 1) d.textureType = MTLTextureType2DMultisample, d.sampleCount = samples;
    d.storageMode = MTLStorageModePrivate, d.usage = usage;
    return [dev newTextureWithDescriptor:d];
}
static id<MTLRenderPipelineState>
pipeline(NSString *vertex, NSString *fragment, NSUInteger samples, BOOL depth)
{
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [shaders newFunctionWithName:vertex], d.fragmentFunction = [shaders newFunctionWithName:fragment];
    d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA32Float, d.rasterSampleCount = samples;
    if (depth) d.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
    NSError *error = nil;
    id<MTLRenderPipelineState> s = [dev newRenderPipelineStateWithDescriptor:d error:&error];
    if (!s) printf("no pipeline: %s\n", error.localizedDescription.UTF8String);
    return s;
}
/* Each sample of a texture of 8 by 8. */
static const float (*
seen(id<MTLTexture> t, id<MTLBuffer> to, NSString *how))[4]
{
    id<MTLCommandBuffer> c = [queue commandBuffer];
    id<MTLComputeCommandEncoder> e = [c computeCommandEncoder];
    [e setComputePipelineState:kernel(how)], [e setTexture:t atIndex:0], [e setBuffer:to offset:0 atIndex:0];
    [e dispatchThreads:MTLSizeMake(8, 8, t.sampleCount) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
    [e endEncoding], [c commit], [c waitUntilCompleted];
    return to.contents;
}
static NSString *
reader(id<MTLTexture> t)
{
    return t.pixelFormat == MTLPixelFormatDepth32Float ? @"deep" : t.sampleCount > 1 ? @"look" : @"one";
}

/* --- where samples are --- */

static void
draw(const char *name, const MTLSamplePosition *places, NSUInteger samples, MTLPrimitiveType type, const float (*at)[4], int count, BOOL each)
{
    MTLTextureUsage usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    id<MTLTexture> color = texture(MTLPixelFormatRGBA32Float, samples, usage), depth = samples > 1 ? texture(MTLPixelFormatDepth32Float, samples, usage) : nil;
    id<MTLBuffer> out = [dev newBufferWithLength:8 * 8 * 4 * 16 options:0], out2 = [dev newBufferWithLength:8 * 8 * 4 * 16 options:0];
    MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor new];
    p.colorAttachments[0].texture = color, p.colorAttachments[0].loadAction = MTLLoadActionClear, p.colorAttachments[0].storeAction = MTLStoreActionStore;
    p.colorAttachments[0].clearColor = MTLClearColorMake(-1, 0, 0, 0);
    if (depth) p.depthAttachment.texture = depth, p.depthAttachment.loadAction = MTLLoadActionClear, p.depthAttachment.storeAction = MTLStoreActionStore, p.depthAttachment.clearDepth = 1;
    if (places) [p setSamplePositions:places count:samples];
    MTLSamplePosition back[4] = {};
    NSUInteger n = [p getSamplePositions:NULL count:0];
    if (n) [p getSamplePositions:back count:n];
    MTLDepthStencilDescriptor *ds = [MTLDepthStencilDescriptor new];
    ds.depthWriteEnabled = YES;
    id<MTLCommandBuffer> c = [queue commandBuffer];
    id<MTLRenderCommandEncoder> e = [c renderCommandEncoderWithDescriptor:p];
    [e setRenderPipelineState:pipeline(at ? @"corners" : @"whole", each ? @"samples" : @"inside", samples, depth != nil)];
    if (depth) [e setDepthStencilState:[dev newDepthStencilStateWithDescriptor:ds]];
    if (at) [e setVertexBytes:at length:(NSUInteger)count * 16 atIndex:0];
    [e drawPrimitives:type vertexStart:0 vertexCount:(NSUInteger)count];
    [e endEncoding], [c commit], [c waitUntilCompleted];
    printf("%s, %lu samples, status %ld, %lu kept:", name, (unsigned long)samples, (long)c.status, (unsigned long)n);
    for (NSUInteger i = 0; i < n && i < 4; i++) printf(" %g,%g", back[i].x, back[i].y);
    const float(*v)[4] = seen(color, out, reader(color)), (*z)[4] = depth ? seen(depth, out2, @"deep") : NULL;
    for (int y = 0; y < 8; y++) {
        printf("\n  ");
        for (int x = 0; x < 8; x++) {
            int mask = 0;
            for (NSUInteger k = 0; k < samples; k++) mask |= (v[(y * 8 + x) * 4 + (int)k][0] != -1) << k;
            printf("%x", mask);
        }
    }
    printf("\n");
    for (int i = 0; i < 64 * 4; i++) {
        if (i % 4 >= (int)samples || v[i][0] == -1 || (i / 4 % 8 + i / 32) % 3) continue;
        printf("  %d,%d,%d: %.4f %.4f %.4f %.4f", i / 4 % 8, i / 32, i % 4, v[i][0], v[i][1], v[i][2], v[i][3]);
        if (z) printf(" deep %.4f", z[i][0]);
        printf("\n");
    }
}

static void
positions(void)
{
    static const MTLSamplePosition sets[][4] = {{{0, 0}, {0.9375, 0.9375}, {0.9375, 0}, {0, 0.9375}}, {{0.5, 0.5}, {0.5, 0.5}, {0.0625, 0.5}, {0.5, 0.0625}},
                                                {{0.25, 0.8125}, {0.75, 0.1875}, {0.125, 0.25}, {0.875, 0.75}}};
    static const float triangle[3][4] = {{0.7, 0.4, 0.1}, {7.6, 2.3, 0.9}, {2.2, 7.8, 0.5}}, line[4][4] = {{0.4, 0.6, 0.2}, {7.3, 4.9, 0.6}, {6.2, 7.7, 0.1}, {5.1, 1.2, 0.7}},
                       point[2][4] = {{2.3, 2.6, 0.3}, {5.75, 5.5, 0.4}};
    printf("sample positions: %d\n", dev.areProgrammableSamplePositionsSupported);
    draw("one sample's line", NULL, 1, MTLPrimitiveTypeLine, line, 4, NO);
    draw("the usual lines", NULL, 4, MTLPrimitiveTypeLine, line, 4, NO);
    for (NSUInteger samples = 2; samples <= 4; samples *= 2) {
        MTLSamplePosition usual[4];
        [dev getDefaultSamplePositions:usual count:samples];
        draw("as usual", NULL, samples, MTLPrimitiveTypeTriangle, triangle, 3, NO);
        draw("the usual ones given", usual, samples, MTLPrimitiveTypeTriangle, triangle, 3, NO);
        for (int i = 0; i < 3; i++) {
            draw("triangle", sets[i], samples, MTLPrimitiveTypeTriangle, triangle, 3, NO);
            draw("lines", sets[i], samples, MTLPrimitiveTypeLine, line, 4, NO);
            draw("points", sets[i], samples, MTLPrimitiveTypePoint, point, 2, NO);
        }
        draw("each sample", sets[2], samples, MTLPrimitiveTypeTriangle, triangle, 3, YES);
    }
    /* Places between the sixteenths a GPU has. */
    for (int i = 0; i < 12; i++) {
        MTLSamplePosition odd[4];
        for (int k = 0; k < 4; k++) odd[k] = MTLSamplePositionMake((i * 4 + k) / 50.f, 0.96f - (i * 4 + k) / 60.f);
        id<MTLTexture> color = texture(MTLPixelFormatRGBA32Float, 4, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
        MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor new];
        p.colorAttachments[0].texture = color, p.colorAttachments[0].loadAction = MTLLoadActionClear, p.colorAttachments[0].storeAction = MTLStoreActionStore;
        [p setSamplePositions:odd count:4];
        id<MTLCommandBuffer> c = [queue commandBuffer];
        id<MTLRenderCommandEncoder> e = [c renderCommandEncoderWithDescriptor:p];
        [e setRenderPipelineState:pipeline(@"whole", @"samples", 4, NO)], [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [e endEncoding], [c commit], [c waitUntilCompleted];
        const float(*v)[4] = seen(color, [dev newBufferWithLength:8 * 8 * 4 * 16 options:0], @"look");
        printf("  between:");
        for (int k = 0; k < 4; k++) printf(" %.3f,%.3f is %g,%g at %.4f,%.4f", odd[k].x, odd[k].y, v[k][2], v[k][3], v[k][0], v[k][1]);
        printf("\n");
    }
}

/* --- filters along a slope --- */

static void
slopes(void)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR32Float width:64 height:64 mipmapped:YES];
    d.storageMode = MTLStorageModeShared;
    id<MTLTexture> t = [dev newTextureWithDescriptor:d];
    for (NSUInteger l = 0; l < d.mipmapLevelCount; l++) {
        NSUInteger w = 64 >> l;
        float texels[64 * 64];
        for (NSUInteger i = 0; i < w * w; i++) texels[i] = (float)l + (i % w + 0.5f) / (float)w / 4;          /* (which level, and how far across) */
        [t replaceRegion:MTLRegionMake2D(0, 0, w, w) mipmapLevel:l withBytes:texels bytesPerRow:w * 4];
    }
    static const float ways[][4] = {{4, 0, 0, 4}, {16, 0, 0, 1}, {1, 0, 0, 16}, {8, 0, 0, 2}, {32, 0, 0, 1}, {4, 0, 0, 1}, {2, 0, 0, 1}, {0.5, 0, 0, 0.25}, {8, 8, -1, 1}, {1, 0, 0, 1}, {64, 0, 0, 2}, {0, 0, 0, 4}};
    enum { Ways = sizeof ways / sizeof *ways };
    float g[Ways][4];
    for (int i = 0; i < Ways; i++) for (int k = 0; k < 4; k++) g[i][k] = ways[i][k] / 64;
    static const int most[] = {1, 2, 4, 8, 16};
    for (int m = 0; m < 5; m++) {
        MTLSamplerDescriptor *s = [MTLSamplerDescriptor new];
        s.minFilter = s.magFilter = MTLSamplerMinMagFilterLinear, s.mipFilter = MTLSamplerMipFilterLinear, s.maxAnisotropy = (NSUInteger)most[m];
        id<MTLBuffer> out = [dev newBufferWithLength:Ways * 16 options:0];
        id<MTLCommandBuffer> c = [queue commandBuffer];
        id<MTLComputeCommandEncoder> e = [c computeCommandEncoder];
        [e setComputePipelineState:kernel(@"slope")], [e setTexture:t atIndex:0], [e setSamplerState:[dev newSamplerStateWithDescriptor:s] atIndex:0];
        [e setBuffer:out offset:0 atIndex:0], [e setBytes:g length:sizeof g atIndex:1];
        [e dispatchThreads:MTLSizeMake(Ways, 1, 1) threadsPerThreadgroup:MTLSizeMake(Ways, 1, 1)];
        [e endEncoding], [c commit], [c waitUntilCompleted];
        printf("slopes, at most %d:", most[m]);
        for (int i = 0; i < Ways; i++) printf(" %.2f", round(((const float(*)[4])out.contents)[i][0] * 20) / 20);
        printf("\n");
    }
}

/* --- small things --- */

static void
narrow(void)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA32Float width:8 height:8 mipmapped:NO];
    d.storageMode = MTLStorageModeShared, d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    id<MTLTexture> t = [dev newTextureWithDescriptor:d];
    d.textureType = MTLTextureType2DArray, d.arrayLength = 2;
    id<MTLTexture> w = [dev newTextureWithDescriptor:d];
    float texels[256];
    for (int i = 0; i < 256; i++) texels[i] = (float)i;
    [t replaceRegion:MTLRegionMake2D(0, 0, 8, 8) mipmapLevel:0 withBytes:texels bytesPerRow:128];
    id<MTLBuffer> out = [dev newBufferWithLength:1024 options:0];
    id<MTLCommandBuffer> c = [queue commandBuffer];
    id<MTLComputeCommandEncoder> e = [c computeCommandEncoder];
    [e setComputePipelineState:kernel(@"narrow")], [e setTexture:t atIndex:0], [e setTexture:w atIndex:1], [e setBuffer:out offset:0 atIndex:0];
    [e dispatchThreads:MTLSizeMake(8, 8, 1) threadsPerThreadgroup:MTLSizeMake(8, 1, 1)];
    [e endEncoding], [c commit], [c waitUntilCompleted];
    printf("16-bit coordinates, status %ld:", (long)c.status);
    for (int i = 0; i < 256; i += 7) printf(" %g", ((const float *)out.contents)[i]);
    [w getBytes:texels bytesPerRow:128 bytesPerImage:1024 fromRegion:MTLRegionMake2D(0, 0, 8, 8) mipmapLevel:0 slice:1];
    printf("\n  written:");
    for (int i = 0; i < 256; i += 7) printf(" %g", texels[i]);
    printf("\n");

    static const int in[] = {2, 5, 7, 11, 13, 17, 19, 23, 29};
    c = [queue commandBuffer], e = [c computeCommandEncoder];
    [e setComputePipelineState:kernel(@"even")], [e setBuffer:out offset:0 atIndex:0], [e setBytes:in length:sizeof in atIndex:1];
    [e dispatchThreads:MTLSizeMake(4, 1, 1) threadsPerThreadgroup:MTLSizeMake(4, 1, 1)];
    [e endEncoding], [c commit], [c waitUntilCompleted];
    printf("uniform values, status %ld:", (long)c.status);
    for (int i = 0; i < 4; i++) printf(" %d", ((const int *)out.contents)[i]);
    printf("\n");
}

/* What may be made of uniform values, and of what type it is. */
static void
uniforms(void)
{
    static const char *const all[] = {
        "int x=a", "uniform<int> x=5", "uniform<int> x(5)", "uniform<int> x=n", "uniform<int> x(n)", "uniform<int> x", "uniform<int> x{}", "a=n", "a=5", "a=b",
        "a+=1", "a+=n", "a+=b", "a++", "++a", "a--", "auto x=-a", "auto x=!z", "auto x=~a", "uniform<float> x=a", "uniform<float> x(a)",
        "uniform<float> x=uniform<float>(a)", "uniform<int> x=a+1", "uniform<int> x=a+n", "uniform<int> x=a+b", "uniform<bool> x=a<b", "uniform<bool> x=a<1",
        "uniform<bool> x=z&&(a<b)", "uniform<int> x=z?a:b", "uniform<int> x=z?1:2", "int x=z?a:n", "uniform<float> x=v.x", "uniform<float> x=v[0]", "float x=v.x",
        "float3 x=v", "uniform<float3> x=v*2.0f", "uniform<float3> x=v+v", "float3 x=v*float3(2)", "uniform<float> x=sin(f)", "float x=dot(v,v)",
        "uniform<float> x=dot(v,v)", "float x=max(f,1.0f)", "if(z)n=1", "while(z)break", "n=o[a]", "o[a]=1", "o[a]=a", "n=n*a", "t[a].sample(s,float2(0))",
        "t[make_uniform(n)].sample(s,float2(0))", "int x=int(a)", "float x=float(a)", "int x=static_cast<int>(a)", "constexpr uniform<int> x=make_uniform(1)",
        "const uniform<int> x=a", "thread uniform<int>&x=a", "uniform<int2> x=make_uniform(int2(1,2))", "uniform<int2> x=int2(1)", "uniform<int2> x(a,b)",
        "uniform<float2x2> x=make_uniform(float2x2(1))", "uniform<float2x2> x=make_uniform(float2x2(1));float2 y=x*float2(1)", "P p;p.b=a", "P p={1,a}",
        "uniform<P> x", "uniform<half> h=make_uniform(1.0h)", "uniform<uint> x=u<<1", "uniform<uint> x=u>>u", "uniform<uint> x=u%u", "uniform<uint> x=u&u",
        "uniform<int> x=a+u", "uniform<float> x=a*f", "uniform<float> x=f*2", "static_assert(is_uniform<uniform<int>>::value,\"\")",
        "static_assert(!is_uniform<int>::value,\"\")", "static_assert(is_uniform_v<uniform<int>>,\"\")",
        "static_assert(is_same<decltype(a+b),uniform<int>>::value,\"\")", "static_assert(is_same<decltype(a+1),uniform<int>>::value,\"\")",
        "static_assert(is_same<decltype(a+n),int>::value,\"\")", "static_assert(is_same<decltype(a<b),uniform<bool>>::value,\"\")",
        "static_assert(is_same<decltype(a+f),uniform<float>>::value,\"\")", "static_assert(is_same<decltype(a+u),uniform<uint>>::value,\"\")",
        "static_assert(is_same<decltype(-a),uniform<int>>::value,\"\")", "static_assert(is_same<decltype(a+=1),thread uniform<int>&>::value,\"\")",
        "static_assert(is_same<decltype(make_uniform(1)),uniform<int>>::value,\"\")", "static_assert(is_same<decltype(v*2.0f),uniform<float3>>::value,\"\")",
        "static_assert(is_same<decltype(v[0]),uniform<float>>::value,\"\")", "static_assert(is_same<decltype(v==v),uniform<bool3>>::value,\"\")",
        "static_assert(is_same<decltype(z?a:b),uniform<int>>::value,\"\")", "static_assert(is_same<decltype(a==1),uniform<bool>>::value,\"\")",
        "static_assert(is_same<decltype(a==n),bool>::value,\"\")", "static_assert(is_same<decltype(a+1),int>::value,\"\")",
        "static_assert(is_same<decltype(f+1),float>::value,\"\")", "static_assert(is_same<decltype(a+=n),thread uniform<int>&>::value,\"\")",
        "static_assert(is_same<decltype(a++),uniform<int>>::value,\"\")", "static_assert(is_same<decltype(!z),uniform<bool>>::value,\"\")",
        "static_assert(is_same<decltype(z&&z),uniform<bool>>::value,\"\")", "static_assert(is_same<decltype(z&&true),bool>::value,\"\")",
        "static_assert(is_same<decltype(z&&z),bool>::value,\"\")", "static_assert(is_same<decltype(a<1),bool>::value,\"\")",
        "static_assert(is_same<decltype(a<<1),int>::value,\"\")"
    };
    for (size_t i = 0; i < sizeof all / sizeof *all; i++) {
        NSString *text = [NSString stringWithFormat:@"#include <metal_stdlib>\n#include <metal_uniform>\nusing namespace metal;\nstruct P { int a; uniform<int> b; };\n"
                                                     "kernel void k(device int *o [[buffer(0)]], constant int &c [[buffer(1)]], array<texture2d<float>, 4> t [[texture(0)]], sampler s [[sampler(0)]]) {\n"
                                                     "    int n = c; uniform<int> a = make_uniform(n); uniform<int> b = a; uniform<float> f = make_uniform(1.5f);\n"
                                                     "    uniform<float3> v = make_uniform(float3(1)); uniform<bool> z = make_uniform(true); uniform<uint> u = make_uniform(3u); %s; }\n", all[i]];
        printf("%s: %s\n", all[i], [dev newLibraryWithSource:text options:nil error:nil] ? "compiled" : "refused");
    }
}

/* What's done with an attachment is said only when the pass is encoded; then the samples are copied elsewhere. */
static void
late(void)
{
    static const float triangle[3][4] = {{0.7, 0.4, 0.1}, {7.6, 2.3, 0.9}, {2.2, 7.8, 0.5}};
    for (int i = 0; i < 6; i++) {
        BOOL parallel = i >= 3;
        MTLTextureUsage usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
        id<MTLTexture> color = texture(MTLPixelFormatRGBA32Float, 4, usage), depth = texture(MTLPixelFormatDepth32Float, 4, usage), to = texture(MTLPixelFormatRGBA32Float, 1, usage),
                       copy = texture(MTLPixelFormatRGBA32Float, 4, usage), copy2 = texture(MTLPixelFormatDepth32Float, 4, usage);
        MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor new];
        MTLStoreAction last = (MTLStoreAction[]){MTLStoreActionStore, MTLStoreActionMultisampleResolve, MTLStoreActionStoreAndMultisampleResolve}[i % 3];
        p.colorAttachments[0].texture = color, p.colorAttachments[0].loadAction = MTLLoadActionClear, p.colorAttachments[0].storeAction = MTLStoreActionUnknown;
        if (last != MTLStoreActionStore) p.colorAttachments[0].resolveTexture = to;
        p.depthAttachment.texture = depth, p.depthAttachment.loadAction = MTLLoadActionClear, p.depthAttachment.storeAction = MTLStoreActionUnknown;
        p.colorAttachments[0].clearColor = MTLClearColorMake(1, 2, 3, 4);
        id<MTLCommandBuffer> c = [queue commandBuffer];
        id<MTLParallelRenderCommandEncoder> all = parallel ? [c parallelRenderCommandEncoderWithDescriptor:p] : nil;
        id<MTLRenderCommandEncoder> e = parallel ? [all renderCommandEncoder] : [c renderCommandEncoderWithDescriptor:p];
        MTLDepthStencilDescriptor *ds = [MTLDepthStencilDescriptor new];
        ds.depthWriteEnabled = YES;
        [e setRenderPipelineState:pipeline(@"corners", @"inside", 4, YES)], [e setDepthStencilState:[dev newDepthStencilStateWithDescriptor:ds]];
        [e setVertexBytes:triangle length:sizeof triangle atIndex:0];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        if (parallel) [e endEncoding], [all setColorStoreAction:last atIndex:0], [all setDepthStoreAction:MTLStoreActionStore], [all endEncoding];
        else [e setColorStoreAction:last atIndex:0], [e setDepthStoreAction:MTLStoreActionStore], [e endEncoding];
        id<MTLBlitCommandEncoder> b = [c blitCommandEncoder];
        if (last != MTLStoreActionMultisampleResolve)
            [b copyFromTexture:color sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(8, 8, 1) toTexture:copy destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)];
        [b copyFromTexture:depth toTexture:copy2];
        [b endEncoding], [c commit], [c waitUntilCompleted];
        printf("store action %lu said late%s, status %ld\n", (unsigned long)last, parallel ? " to several" : "", (long)c.status);
        id<MTLTexture> shown[] = {last != MTLStoreActionMultisampleResolve ? copy : nil, copy2, last != MTLStoreActionStore ? to : nil};
        for (int k = 0; k < 3; k++) {
            if (!shown[k]) continue;
            const float(*v)[4] = seen(shown[k], [dev newBufferWithLength:8 * 8 * 4 * 16 options:0], reader(shown[k]));
            printf(" ");
            for (int n = 0; n < 256; n += k == 2 ? 20 : 11) printf(" %.4f", v[n][0]);
            printf("\n");
        }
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
        printf("Common1: %d\n", [dev supportsFamily:MTLGPUFamilyCommon1]);
        positions(), slopes(), narrow(), uniforms(), late();
    }
    return 0;
}
