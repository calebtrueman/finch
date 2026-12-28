// SPDX-License-Identifier: MIT OR Apache-2.0
// What a Metal device says it can do, next to it being done: each query an app may ask before it uses
// something, then what that something gives. The same on macOS's and Finch's, or the device mustn't say so.
// (What Finch's says no to is in metal-limits-test.)
#import <Metal/Metal.h>
#import <dlfcn.h>

static id<MTLDevice> dev;
static id<MTLCommandQueue> queue;

static id<MTLLibrary>
library(NSString *text)
{
    NSError *error = nil;
    id<MTLLibrary> l = [dev newLibraryWithSource:[@"#include <metal_stdlib>\nusing namespace metal;\n" stringByAppendingString:text] options:nil error:&error];
    if (!l) printf("no library: %s\n", error.localizedDescription.UTF8String);
    return l;
}
static id<MTLComputePipelineState>
kernel(id<MTLLibrary> l, NSString *name)
{
    NSError *error = nil;
    id<MTLFunction> f = [l newFunctionWithName:name];
    id<MTLComputePipelineState> s = f ? [dev newComputePipelineStateWithFunction:f error:&error] : nil;
    if (!s) printf("no pipeline %s: %s\n", name.UTF8String, error.localizedDescription.UTF8String);
    return s;
}
static void
run(void (^fill)(id<MTLComputeCommandEncoder> e), MTLSize threads)
{
    id<MTLCommandBuffer> c = [queue commandBuffer];
    id<MTLComputeCommandEncoder> e = [c computeCommandEncoder];
    fill(e);
    [e dispatchThreads:threads threadsPerThreadgroup:MTLSizeMake(MIN(threads.width, 8u), 1, 1)];
    [e endEncoding], [c commit], [c waitUntilCompleted];
    printf(" status %ld:", (long)c.status);
}

/* --- textures a shader reads and writes --- */

static void
textures(void)
{
    printf("read-write textures: tier %lu\n", (unsigned long)dev.readWriteTextureSupport);
    static const struct { MTLPixelFormat f; char kind; int bytes; } formats[] = {   /* (those of the second tier) */
        {MTLPixelFormatR32Float, 'f', 4}, {MTLPixelFormatR32Uint, 'u', 4}, {MTLPixelFormatR32Sint, 'i', 4}, {MTLPixelFormatRGBA32Float, 'f', 16}, {MTLPixelFormatRGBA32Uint, 'u', 16},
        {MTLPixelFormatRGBA32Sint, 'i', 16}, {MTLPixelFormatRGBA16Float, 'f', 8}, {MTLPixelFormatRGBA16Uint, 'u', 8}, {MTLPixelFormatRGBA16Sint, 'i', 8},
        {MTLPixelFormatRGBA8Unorm, 'f', 4}, {MTLPixelFormatRGBA8Uint, 'u', 4}, {MTLPixelFormatRGBA8Sint, 'i', 4}, {MTLPixelFormatR16Float, 'f', 2}, {MTLPixelFormatR16Uint, 'u', 2},
        {MTLPixelFormatR16Sint, 'i', 2}, {MTLPixelFormatR8Unorm, 'f', 1}, {MTLPixelFormatR8Uint, 'u', 1}, {MTLPixelFormatR8Sint, 'i', 1}};
    NSMutableString *text = [NSMutableString string];
    for (NSString *t in @[ @"float", @"uint", @"int" ])
        [text appendFormat:@"kernel void %c(texture2d<%@, access::read_write> t [[texture(0)]], texture2d_array<%@, access::read_write> a [[texture(1)]], uint2 at [[thread_position_in_grid]]) {\n"
                            "    %@4 v = t.read(at); t.write(v * 2, at); t.fence(); v = t.read(at); t.write(v + 1, at); t.fence(); a.write(t.read(at), at, 1); a.fence(); a.write(a.read(at, 1) + v, at, 0);\n}\n",
                           (char)[t characterAtIndex:0], t, t, t];
    id<MTLLibrary> l = library(text);
    for (unsigned i = 0; i < sizeof formats / sizeof *formats; i++) {
        id<MTLComputePipelineState> s = kernel(l, [NSString stringWithFormat:@"%c", formats[i].kind]);
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:formats[i].f width:8 height:4 mipmapped:NO];
        d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite, d.storageMode = MTLStorageModeShared;
        id<MTLTexture> t = [dev newTextureWithDescriptor:d];
        d.textureType = MTLTextureType2DArray, d.arrayLength = 2;
        id<MTLTexture> a = [dev newTextureWithDescriptor:d];
        uint8_t bytes[8 * 4 * 16];
        for (unsigned k = 0; k < sizeof bytes; k++) bytes[k] = (uint8_t)(k * 5 % 60);
        [t replaceRegion:MTLRegionMake2D(0, 0, 8, 4) mipmapLevel:0 withBytes:bytes bytesPerRow:(NSUInteger)formats[i].bytes * 8];
        run(^(id<MTLComputeCommandEncoder> e) { [e setComputePipelineState:s], [e setTexture:t atIndex:0], [e setTexture:a atIndex:1]; }, MTLSizeMake(8, 4, 1));
        for (int k = 0; k < 3; k++) {
            [k ? a : t getBytes:bytes bytesPerRow:(NSUInteger)formats[i].bytes * 8 bytesPerImage:0 fromRegion:MTLRegionMake2D(0, 0, 8, 4) mipmapLevel:0 slice:k == 2];
            for (int n = 0; n < 16; n++) printf("%s%02x", n % 4 ? "" : " ", bytes[formats[i].bytes * 8 + n]);
        }
        puts("");
    }
}

/* --- argument buffers of the second tier: thousands of textures, found by numbers the GPU works out, and written by it --- */

static void
arguments(void)
{
    printf("argument buffers: tier %lu\n", (unsigned long)dev.argumentBuffersSupport + 1);
    enum { Count = 1000 };
    id<MTLLibrary> l = library(@"struct One { texture2d<uint> t; sampler s; device uint *more; uint number; };\n"
                                "struct Outer { constant One *all; device One *copy; array<texture2d<uint>, 4> few; };\n"
                                "kernel void copy(constant Outer &o [[buffer(0)]], uint i [[thread_position_in_grid]]) { o.copy[i] = o.all[(i * 7) % 1000]; }\n"
                                "kernel void see(constant Outer &o [[buffer(0)]], device uint *out [[buffer(1)]], uint i [[thread_position_in_grid]]) {\n"
                                "    uint k = (i * 373) % 1000;\n    out[i] = o.copy[k].t.read(uint2(i & 1, 0)).x + o.copy[k].more[i & 3] * 1000 + o.copy[k].number * 100000 + o.few[i & 3].read(uint2(0)).x;\n"
                                "    o.copy[k].more[3] = k;\n}\n");
    struct One { MTLResourceID t, s; uint64_t more; uint32_t number, pad; };
    struct Outer { uint64_t all, copy; MTLResourceID few[4]; };
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR32Uint width:2 height:1 mipmapped:NO];
    d.storageMode = MTLStorageModeShared;
    MTLSamplerDescriptor *sampler = [MTLSamplerDescriptor new];
    sampler.supportArgumentBuffers = YES;
    id<MTLSamplerState> s = [dev newSamplerStateWithDescriptor:sampler];
    id<MTLBuffer> all = [dev newBufferWithLength:Count * sizeof(struct One) options:0], copy = [dev newBufferWithLength:Count * sizeof(struct One) options:0],
                  more = [dev newBufferWithLength:Count * 16 options:0], outer = [dev newBufferWithLength:sizeof(struct Outer) options:0], out = [dev newBufferWithLength:4096 options:0];
    NSMutableArray *textures = [NSMutableArray array];
    for (uint32_t i = 0; i < Count; i++) {
        uint32_t v[2] = {i, i + 500};
        id<MTLTexture> t = [dev newTextureWithDescriptor:d];
        [t replaceRegion:MTLRegionMake2D(0, 0, 2, 1) mipmapLevel:0 withBytes:v bytesPerRow:8];
        [textures addObject:t];
        ((struct One *)all.contents)[i] = (struct One){t.gpuResourceID, s.gpuResourceID, more.gpuAddress + i * 16, i % 13, 0};
        for (uint32_t k = 0; k < 4; k++) ((uint32_t *)more.contents)[i * 4 + k] = i % 7 + k;
    }
    struct Outer *o = outer.contents;
    o->all = all.gpuAddress, o->copy = copy.gpuAddress;
    for (int i = 0; i < 4; i++) o->few[i] = [textures[(NSUInteger)i * 11] gpuResourceID];
    void (^use)(id<MTLComputeCommandEncoder>) = ^(id<MTLComputeCommandEncoder> e) {
        [e setBuffer:outer offset:0 atIndex:0], [e setBuffer:out offset:0 atIndex:1];
        [e useResource:all usage:MTLResourceUsageRead], [e useResource:copy usage:MTLResourceUsageRead | MTLResourceUsageWrite], [e useResource:more usage:MTLResourceUsageRead | MTLResourceUsageWrite];
        for (id<MTLTexture> t in textures) [e useResource:t usage:MTLResourceUsageRead];
    };
    id<MTLComputePipelineState> first = kernel(l, @"copy"), second = kernel(l, @"see");
    if (!first || !second) return;
    run(^(id<MTLComputeCommandEncoder> e) { [e setComputePipelineState:first], use(e); }, MTLSizeMake(Count, 1, 1));
    run(^(id<MTLComputeCommandEncoder> e) { [e setComputePipelineState:second], use(e); }, MTLSizeMake(200, 1, 1));
    for (int i = 0; i < 200; i += 9) printf(" %u", ((const uint32_t *)out.contents)[i]);
    puts("");
    for (int i = 0; i < 4000; i += 211) printf(" %u", ((const uint32_t *)more.contents)[i]);
    puts("");
}

/* --- what a fragment may ask of where it is in its triangle, and of the level it would sample --- */

static void
fragments(void)
{
    printf("levels: %d, interpolation in the shader: %d, barycentrics: %d %d\n", dev.supportsQueryTextureLOD, dev.supportsPullModelInterpolation, dev.supportsShaderBarycentricCoordinates,
           [(id)dev areBarycentricCoordsSupported]);
    id<MTLLibrary> l = library(@"struct Out { float4 at [[position]]; float2 t; };\nstruct In { interpolant<float2, interpolation::perspective> t; float4 at [[position]]; };\n"
                                "vertex Out corner(uint i [[vertex_id]]) { float2 p = float2(i == 1 ? 3 : -1, i == 2 ? 3 : -1); float w = 1 + i * 0.75; return {float4(p, 0, 1) * w, float2(i * 0.7, p.x * 2.5)}; }\n"
                                "struct Bary { float3 b [[barycentric_coord]]; float3 n [[barycentric_coord, center_no_perspective]]; };\n"
                                "fragment void see(In in [[stage_in]], float3 b [[barycentric_coord]], uint id [[primitive_id]], texture2d<float> t [[texture(0)]], texture3d<float> v [[texture(1)]],\n"
                                "                  texturecube<float> c [[texture(2)]], sampler s [[sampler(0)]], device float *out [[buffer(0)]]) {\n"
                                "    device float *o = out + (uint(in.at.y) * 8 + uint(in.at.x)) * 10;\n    float2 at = in.t.interpolate_at_center();\n"
                                "    o[0] = b.x; o[1] = b.y; o[2] = b.z; o[3] = t.calculate_unclamped_lod(s, at * 3); o[4] = t.calculate_clamped_lod(s, at * 3); o[5] = v.calculate_unclamped_lod(s, float3(at, 0));\n"
                                "    o[6] = t.calculate_unclamped_lod(s, at * at * 0.01); o[7] = t.calculate_clamped_lod(s, at * at * 0.01); o[8] = in.t.interpolate_at_offset(float2(0.25, 0.75)).y; o[9] = id;\n}\n");
    NSError *error = nil;
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [l newFunctionWithName:@"corner"], d.fragmentFunction = [l newFunctionWithName:@"see"];
    d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
    id<MTLRenderPipelineState> state = l ? [dev newRenderPipelineStateWithDescriptor:d error:&error] : nil;
    if (!state) {
        printf("no pipeline: %s\n", error.localizedDescription.UTF8String);
        return;
    }
    MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:64 height:32 mipmapped:YES];
    id<MTLTexture> flat = [dev newTextureWithDescriptor:t];
    t.textureType = MTLTextureType3D, t.height = 64, t.depth = 16, t.mipmapLevelCount = 7;
    id<MTLTexture> deep = [dev newTextureWithDescriptor:t];
    id<MTLTexture> cube = [dev newTextureWithDescriptor:[MTLTextureDescriptor textureCubeDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm size:16 mipmapped:YES]];
    t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:8 height:8 mipmapped:NO];
    t.usage = MTLTextureUsageRenderTarget;
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor new];
    pass.colorAttachments[0].texture = [dev newTextureWithDescriptor:t], pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    MTLSamplerDescriptor *sd = [MTLSamplerDescriptor new];
    sd.minFilter = sd.magFilter = MTLSamplerMinMagFilterLinear, sd.mipFilter = MTLSamplerMipFilterLinear;
    id<MTLBuffer> out = [dev newBufferWithLength:64 * 40 options:0];
    id<MTLCommandBuffer> c = [queue commandBuffer];
    id<MTLRenderCommandEncoder> e = [c renderCommandEncoderWithDescriptor:pass];
    [e setRenderPipelineState:state], [e setFragmentTexture:flat atIndex:0], [e setFragmentTexture:deep atIndex:1], [e setFragmentTexture:cube atIndex:2];
    [e setFragmentSamplerState:[dev newSamplerStateWithDescriptor:sd] atIndex:0], [e setFragmentBuffer:out offset:0 atIndex:0];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [e endEncoding], [c commit], [c waitUntilCompleted];
    printf(" status %ld\n", (long)c.status);
    for (int i = 0; i < 64; i += 7, puts(""))
        for (int k = 0; k < 10; k++) printf(" %.2f", ((const float *)out.contents)[i * 10 + k] + 1e-4f);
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
        textures(), arguments(), fragments();
    }
    return 0;
}
