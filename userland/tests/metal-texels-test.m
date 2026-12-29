/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The software device takes a wave's texels at once when all threads use the same texture, and one by one when they don't. Both must give the same bits:
 * here every kernel runs with one texture and with two that are views of it, taken in turn. Coordinates lie inside, outside, far away and nowhere.
 * The same for drawing: blending, depth tests and resolves of the commonest kinds have ways of their own, and are held against the general ones, which a second
 * colour that nothing uses, or a stencil test that always passes, makes the device take.
 * (Finch's device only: it reads outside of textures too, and what macOS gives is compared in metal-compute-test.)
 */
#import "metal-device.h"
#import <Foundation/Foundation.h>

enum { Threads = 512 };
static id<MTLDevice> dev;
static id<MTLCommandQueue> queue;

static NSString *const kSource = @"#include <metal_stdlib>\n"
"using namespace metal;\n"
"struct Two { array<texture2d<float>, 2> t [[id(0)]]; array<texture2d_array<float>, 2> a [[id(2)]]; array<texture2d<float, access::write>, 2> w [[id(4)]]; sampler s [[id(6)]]; };\n"
"kernel void sampled(constant Two &two [[buffer(0)]], const device float4 *c [[buffer(1)]], device float4 *out [[buffer(2)]], constant uint &views [[buffer(3)]],\n"
"  uint i [[thread_position_in_grid]]) { uint k = i & 1 & views; out[i] = two.t[k].sample(two.s, c[i].xy); }\n"
"kernel void levelled(constant Two &two [[buffer(0)]], const device float4 *c [[buffer(1)]], device float4 *out [[buffer(2)]], constant uint &views [[buffer(3)]],\n"
"  uint i [[thread_position_in_grid]]) { uint k = i & 1 & views; if (i % 7 == 3) out[i] = 0; else out[i] = two.t[k].sample(two.s, c[i].xy, level(c[i].z), int2(i & 3, -2)); }\n"
"kernel void sloped(constant Two &two [[buffer(0)]], const device float4 *c [[buffer(1)]], device half4 *out [[buffer(2)]], constant uint &views [[buffer(3)]],\n"
"  uint i [[thread_position_in_grid]]) { uint k = i & 1 & views; out[i] = half4(two.a[k].sample(two.s, c[i].xy, 1, gradient2d(c[i].zw * 0.01, c[i].wz * 0.02))); }\n"
"kernel void readout(constant Two &two [[buffer(0)]], const device float4 *c [[buffer(1)]], device float4 *out [[buffer(2)]], constant uint &views [[buffer(3)]],\n"
"  uint i [[thread_position_in_grid]]) { uint k = i & 1 & views; uint2 p = i < 256 ? uint2(i & 31, i >> 5) : uint2(i * 7 % 41, i * 5 % 29); if (i % 11 == 5) p.x = ~0u;\n"
"  out[i] = two.t[k].read(p) + 10 * two.a[k].read(p, 1); }\n"
"kernel void written(constant Two &two [[buffer(0)]], const device float4 *c [[buffer(1)]], constant uint &views [[buffer(3)]], uint i [[thread_position_in_grid]]) {\n"
"  uint k = i & 1 & views; uint2 p = i < 256 ? uint2(i & 31, i >> 5) : uint2(i * 7 % 41, 8 + i * 5 % 29); if (i % 13 != 5) two.w[k].write(c[i], p); }\n";

static id<MTLTexture>
texture(MTLPixelFormat format, NSUInteger levels, NSUInteger slices)
{
    MTLTextureDescriptor *d = [[MTLTextureDescriptor alloc] init];
    d.textureType = slices > 1 ? MTLTextureType2DArray : MTLTextureType2D, d.pixelFormat = format, d.arrayLength = slices;
    d.width = 37, d.height = 21, d.mipmapLevelCount = levels;
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite | MTLTextureUsageRenderTarget | MTLTextureUsagePixelFormatView;
    return [dev newTextureWithDescriptor:d];
}
/* Numbers of the format's own, written by its (one by one) way for a texel. */
static void
fill(id<MTLTexture> t, NSUInteger bytes, BOOL halves, BOOL floats)
{
    uint32_t seed = 12345;
    for (NSUInteger s = 0; s < t.arrayLength; s++)
        for (NSUInteger l = 0; l < t.mipmapLevelCount; l++) {
            NSUInteger w = MAX(t.width >> l, 1u), h = MAX(t.height >> l, 1u), n = w * h * bytes;
            uint8_t *all = malloc(n);
            for (NSUInteger i = 0; i < n; i++)
                seed = seed * 1103515245 + 12345, all[i] = (uint8_t)(seed >> 16);
            for (NSUInteger i = 0; halves && i < n / 2; i++)
                ((__fp16 *)all)[i] = i % 97 == 5 ? INFINITY : (__fp16)((float)(((uint16_t *)all)[i] % 5000) / 1000 - 1);
            for (NSUInteger i = 0; floats && i < n / 4; i++)
                ((float *)all)[i] = (float)(((uint32_t *)all)[i] % 5000000) / 1000000 - 1;
            [t replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:l slice:s withBytes:all bytesPerRow:w * bytes bytesPerImage:n];
            free(all);
        }
}

static void
run(id<MTLComputePipelineState> p, id<MTLBuffer> two, id<MTLBuffer> coordinates, id<MTLBuffer> out, uint32_t views, NSArray<id<MTLTexture>> *used)
{
    id<MTLCommandBuffer> b = [queue commandBuffer];
    id<MTLComputeCommandEncoder> e = [b computeCommandEncoder];
    [e setComputePipelineState:p], [e setBuffer:two offset:0 atIndex:0], [e setBuffer:coordinates offset:0 atIndex:1], [e setBuffer:out offset:0 atIndex:2];
    [e setBytes:&views length:4 atIndex:3];
    for (id<MTLTexture> t in used)
        [e useResource:t usage:MTLResourceUsageRead | MTLResourceUsageWrite];
    [e dispatchThreads:MTLSizeMake(Threads, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
    [e endEncoding], [b commit], [b waitUntilCompleted];
    if (b.error)
        printf("%s\n", b.error.localizedDescription.UTF8String);
}

static unsigned total, wrong, empty;
static void
compare(NSString *name, const char *what, const void *a, const void *b, size_t length)
{
    total++;
    size_t zeros = 0;
    while (zeros < length && !((const uint8_t *)a)[zeros])
        zeros++;
    if (zeros == length && empty++ < 10)
        printf("%s, %s: nothing but zeros\n", name.UTF8String, what);
    if (!memcmp(a, b, length))
        return;
    size_t i = 0;
    while (((const uint8_t *)a)[i] == ((const uint8_t *)b)[i])
        i++;
    if (wrong++ < 40)
        printf("%s, %s: other bits from byte %zu on\n", name.UTF8String, what, i);
}

/* --- drawing --- */

static NSString *const kDrawing = @"#include <metal_stdlib>\n"
"using namespace metal;\n"
"struct V { float4 at [[position]]; float4 color; };\n"
"struct Two { float4 a [[color(0), index(0)]]; float4 b [[color(0), index(1)]]; };\n"
"vertex V corner(uint i [[vertex_id]], const device float *r [[buffer(0)]]) { const device float *p = r + 8 * i;\n"
"  V v; v.at = float4(p[0], p[1], p[2], 1); v.color = float4(p[3], p[4], p[5], p[6]); return v; }\n"
"fragment float4 plain(V v [[stage_in]]) { return v.color; }\n"
"fragment half4 halves(V v [[stage_in]]) { return half4(v.color); }\n"
"fragment Two general(V v [[stage_in]]) { return {v.color, 0}; }\n"
"struct TwoHalves { half4 a [[color(0), index(0)]]; half4 b [[color(0), index(1)]]; };\n"
"fragment TwoHalves generalHalves(V v [[stage_in]]) { return {half4(v.color), 0}; }\n"
"kernel void one(texture2d<float> t [[texture(0)]], device float4 *out [[buffer(0)]], uint2 p [[thread_position_in_grid]]) { out[(p.y * 64 + p.x) * 4] = t.read(p); }\n"
"kernel void many(texture2d_ms<float> t [[texture(0)]], device float4 *out [[buffer(0)]], uint2 p [[thread_position_in_grid]]) {\n"
"  for (uint k = 0; k < t.get_num_samples(); k++) out[(p.y * 64 + p.x) * 4 + k] = t.read(p, k); }\n"
"struct Masked { float4 a [[color(0)]]; uint m [[sample_mask]]; };\n"
"fragment Masked masked(V v [[stage_in]]) { return {v.color, v.color.r > -9 ? ~0u : 0}; }\n"
"kernel void manyMixed(texture2d_ms<float> t [[texture(0)]], device float4 *out [[buffer(0)]], uint2 p [[thread_position_in_grid]]) {\n"
"  uint n = t.get_num_samples(); for (uint k = 0; k < n; k++) { uint s = (k + p.x) % n; out[(p.y * 64 + p.x) * 4 + s] = t.read(p, s); } }\n"
"kernel void oneDepth(depth2d<float> t [[texture(0)]], device float4 *out [[buffer(0)]], uint2 p [[thread_position_in_grid]]) { out[(p.y * 64 + p.x) * 4] = t.read(p); }\n"
"kernel void manyDepths(depth2d_ms<float> t [[texture(0)]], device float4 *out [[buffer(0)]], uint2 p [[thread_position_in_grid]]) {\n"
"  for (uint k = 0; k < t.get_num_samples(); k++) out[(p.y * 64 + p.x) * 4 + k] = t.read(p, k); }\n";

static id<MTLTexture>
target(MTLPixelFormat format, NSUInteger samples)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:64 height:64 mipmapped:NO];
    d.textureType = samples > 1 ? MTLTextureType2DMultisample : MTLTextureType2D, d.sampleCount = samples;
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead, d.storageMode = samples > 1 ? MTLStorageModePrivate : MTLStorageModeShared;
    return [dev newTextureWithDescriptor:d];
}
static NSData *
samplesOf(id<MTLLibrary> library, id<MTLTexture> t, BOOL depth, NSString *name)
{
    name = name ?: depth ? (t.sampleCount > 1 ? @"manyDepths" : @"oneDepth") : t.sampleCount > 1 ? @"many" : @"one";
    id<MTLBuffer> out = [dev newBufferWithLength:64 * 64 * 4 * 16 options:0];
    id<MTLCommandBuffer> b = [queue commandBuffer];
    id<MTLComputeCommandEncoder> e = [b computeCommandEncoder];
    [e setComputePipelineState:[dev newComputePipelineStateWithFunction:[library newFunctionWithName:name] error:NULL]];
    [e setTexture:t atIndex:0], [e setBuffer:out offset:0 atIndex:0];
    [e dispatchThreads:MTLSizeMake(64, 64, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)], [e endEncoding], [b commit], [b waitUntilCompleted];
    return [NSData dataWithBytes:out.contents length:out.length];
}

static void
drawing(void)
{
    NSError *error = nil;
    id<MTLLibrary> library = [dev newLibraryWithSource:kDrawing options:nil error:&error];
    if (!library) {
        printf("%s\n", error.localizedDescription.UTF8String), wrong++;
        return;
    }
    enum { Triangles = 40 };
    float corners[Triangles * 3][8];
    uint32_t seed = 99;
    for (int i = 0; i < Triangles * 3; i++)
        for (int k = 0; k < 8; k++) {
            seed = seed * 1103515245 + 12345;
            float f = (float)(seed >> 16 & 0x7fff) / 32767;
            corners[i][k] = k < 2 ? f * 2.6f - 1.3f : k == 2 ? f : f * 1.3f - 0.15f;      /* (colours also below 0 and over 1) */
        }
    id<MTLBuffer> vertices = [dev newBufferWithBytes:corners length:sizeof corners options:0];
    for (NSUInteger samples = 1; samples <= 4; samples *= 2)
        for (int format = 0; format < 2; format++)
            for (int way = 0; way < 40; way++) @autoreleasepool {
                /* as quick as it goes; the general ways; a stencil beside the depth that isn't used; and a function that says which samples it's for */
                NSData *colors[4], *depths[4];
                for (int kind = 0; kind < 4; kind++) {
                    const BOOL general = kind == 1;
                    if (kind == 3 && way & 1)
                        continue;                /* (there's one with floats only) */
                    MTLRenderPipelineDescriptor *d = [[MTLRenderPipelineDescriptor alloc] init];
                    d.vertexFunction = [library newFunctionWithName:@"corner"];
                    d.fragmentFunction = [library newFunctionWithName:kind == 3 ? @"masked" : way & 1 ? (general ? @"generalHalves" : @"halves") : general ? @"general" : @"plain"];
                    d.rasterSampleCount = samples, d.depthAttachmentPixelFormat = d.stencilAttachmentPixelFormat = MTLPixelFormatDepth32Float_Stencil8;
                    if (!kind)
                        d.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float, d.stencilAttachmentPixelFormat = MTLPixelFormatInvalid;
                    MTLRenderPipelineColorAttachmentDescriptor *c = d.colorAttachments[0];
                    c.pixelFormat = format ? MTLPixelFormatBGRA8Unorm : MTLPixelFormatRGBA8Unorm;
                    c.blendingEnabled = way > 1;
                    c.sourceRGBBlendFactor = way % 15, c.destinationRGBBlendFactor = (way * 7 + 3) % 15, c.sourceAlphaBlendFactor = (way * 4 + 1) % 15, c.destinationAlphaBlendFactor = (way * 11 + 5) % 15;
                    c.rgbBlendOperation = way < 20 ? 0 : way % 5, c.alphaBlendOperation = way < 10 ? 0 : (way / 5) % 5;
                    id<MTLRenderPipelineState> p = [dev newRenderPipelineStateWithDescriptor:d error:&error];
                    if (!p) {
                        printf("%s\n", error.localizedDescription.UTF8String), wrong++;
                        return;
                    }
                    MTLDepthStencilDescriptor *dd = [[MTLDepthStencilDescriptor alloc] init];
                    dd.depthCompareFunction = way % 8 == 0 ? MTLCompareFunctionAlways : way % 8, dd.depthWriteEnabled = way % 3 != 2;
                    if (general) {
                        MTLStencilDescriptor *st = [[MTLStencilDescriptor alloc] init];
                        st.depthStencilPassOperation = MTLStencilOperationIncrementWrap;
                        dd.frontFaceStencil = dd.backFaceStencil = st;
                    }
                    id<MTLTexture> color = target(c.pixelFormat, samples), z = target(d.depthAttachmentPixelFormat, samples), resolved = samples > 1 ? target(c.pixelFormat, 1) : nil;
                    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
                    pass.colorAttachments[0].texture = color, pass.colorAttachments[0].loadAction = MTLLoadActionClear, pass.colorAttachments[0].clearColor = MTLClearColorMake(.2, .4, .6, .7);
                    pass.colorAttachments[0].storeAction = resolved ? MTLStoreActionStoreAndMultisampleResolve : MTLStoreActionStore, pass.colorAttachments[0].resolveTexture = resolved;
                    pass.depthAttachment.texture = z, pass.depthAttachment.loadAction = MTLLoadActionClear, pass.depthAttachment.clearDepth = .5, pass.depthAttachment.storeAction = MTLStoreActionStore;
                    if (kind)
                        pass.stencilAttachment.texture = z, pass.stencilAttachment.loadAction = MTLLoadActionClear;
                    id<MTLCommandBuffer> b = [queue commandBuffer];
                    id<MTLRenderCommandEncoder> e = [b renderCommandEncoderWithDescriptor:pass];
                    [e setRenderPipelineState:p], [e setDepthStencilState:[dev newDepthStencilStateWithDescriptor:dd]], [e setVertexBuffer:vertices offset:0 atIndex:0];
                    [e setBlendColorRed:.3f green:.5f blue:.9f alpha:.6f];
                    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:Triangles * 3], [e endEncoding], [b commit], [b waitUntilCompleted];
                    if (b.error)
                        printf("%s\n", b.error.localizedDescription.UTF8String), wrong++;
                    colors[kind] = samplesOf(library, color, NO, nil), depths[kind] = samplesOf(library, z, YES, nil);
                    if (resolved) {
                        /* what the samples' mean is, rounded as the general way does it */
                        NSData *mixed = samplesOf(library, color, NO, @"manyMixed");
                        compare([NSString stringWithFormat:@"%lu samples, format %d, way %d", (unsigned long)samples, format, way], "read", colors[kind].bytes, mixed.bytes, mixed.length);
                        const float *f = colors[kind].bytes;
                        uint8_t mean[64 * 64 * 4], got[64 * 64 * 4];
                        for (int i = 0; i < 64 * 64; i++)
                            for (int k = 0; k < 4; k++) {
                                float sum = 0;
                                for (NSUInteger n = 0; n < samples; n++)
                                    sum += f[i * 16 + n * 4 + (NSUInteger)k];
                                mean[i * 4 + (format && k != 3 ? 2 - k : k)] = (uint8_t)lrint((double)(sum / samples) * 255);
                            }
                        [resolved getBytes:got bytesPerRow:256 fromRegion:MTLRegionMake2D(0, 0, 64, 64) mipmapLevel:0];
                        compare([NSString stringWithFormat:@"%lu samples, format %d, way %d", (unsigned long)samples, format, way], "resolve", mean, got, sizeof got);
                    }
                }
                NSString *name = [NSString stringWithFormat:@"%lu samples, format %d, way %d", (unsigned long)samples, format, way];
                static const char *const kinds[4][2] = {{"colour", "depth"}, {NULL, NULL}, {"colour beside a stencil", "depth beside a stencil"}, {"colour with a mask", "depth with a mask"}};
                for (int kind = 0; kind < 4; kind++)
                    if (kind != 1 && colors[kind])
                        compare(name, kinds[kind][0], colors[kind].bytes, colors[1].bytes, colors[1].length), compare(name, kinds[kind][1], depths[kind].bytes, depths[1].bytes, depths[1].length);
            }
}

int
main(void)
{
    @autoreleasepool {
        dev = TEST_DEVICE_FOR("texels");
        queue = [dev newCommandQueue];
        NSError *error = nil;
        id<MTLLibrary> library = [dev newLibraryWithSource:kSource options:nil error:&error];
        if (!library)
            return printf("%s\n", error.localizedDescription.UTF8String), 1;
        id<MTLComputePipelineState> pipelines[5];
        static const char *const names[5] = {"sampled", "levelled", "sloped", "readout", "written"};
        for (int i = 0; i < 5; i++)
            if (!(pipelines[i] = [dev newComputePipelineStateWithFunction:[library newFunctionWithName:@(names[i])] error:&error]))
                return printf("%s\n", error.localizedDescription.UTF8String), 1;
        id<MTLArgumentEncoder> encoder = [[library newFunctionWithName:@"sampled"] newArgumentEncoderWithBufferIndex:0];

        id<MTLBuffer> coordinates[2];
        for (int pixels = 0; pixels < 2; pixels++) {
            coordinates[pixels] = [dev newBufferWithLength:Threads * 16 options:0];
            float *c = coordinates[pixels].contents;
            for (int i = 0; i < Threads; i++) {
                float x = i < 256 ? (float)(i & 31) + 0.5f : (float)(i * 37 % 101) / 23 - 1.2f, y = i < 256 ? (float)(i >> 5) + 0.5f : (float)(i * 53 % 211) / 47 - 1.5f;
                if (i < 256 ? !pixels : pixels)
                    x = i < 256 ? x / 37 : x * 37, y = i < 256 ? y / 21 : y * 21;
                c[4 * i] = x, c[4 * i + 1] = y, c[4 * i + 2] = (float)(i % 50) / 9 - 0.5f, c[4 * i + 3] = (float)(i % 17) / 3 - 2;
            }
            c[4 * 300] = INFINITY, c[4 * 301 + 1] = -INFINITY, c[4 * 302] = NAN, c[4 * 303 + 1] = NAN, c[4 * 304] = 3e9f, c[4 * 305] = -3e9f, c[4 * 306] = -0.f;
        }
        static const struct { MTLPixelFormat f; uint8_t bytes; } formats[] = {
            {MTLPixelFormatA8Unorm, 1}, {MTLPixelFormatR8Unorm, 1}, {MTLPixelFormatR8Unorm_sRGB, 1}, {MTLPixelFormatR8Snorm, 1}, {MTLPixelFormatR16Unorm, 2}, {MTLPixelFormatR16Float, 2},
            {MTLPixelFormatRG8Unorm, 2}, {MTLPixelFormatB5G6R5Unorm, 2}, {MTLPixelFormatR32Float, 4}, {MTLPixelFormatRG16Unorm, 4}, {MTLPixelFormatRG16Float, 4}, {MTLPixelFormatRGBA8Unorm, 4},
            {MTLPixelFormatRGBA8Unorm_sRGB, 4}, {MTLPixelFormatRGBA8Snorm, 4}, {MTLPixelFormatBGRA8Unorm, 4}, {MTLPixelFormatBGRA8Unorm_sRGB, 4}, {MTLPixelFormatRGB10A2Unorm, 4},
            {MTLPixelFormatRG11B10Float, 4}, {MTLPixelFormatRGB9E5Float, 4}, {MTLPixelFormatRG32Float, 8}, {MTLPixelFormatRGBA16Unorm, 8}, {MTLPixelFormatRGBA16Float, 8}, {MTLPixelFormatRGBA32Float, 16}};
        id<MTLBuffer> out[2] = {[dev newBufferWithLength:Threads * 16 options:0], [dev newBufferWithLength:Threads * 16 options:0]};
        for (size_t f = 0; f < sizeof formats / sizeof *formats; f++) @autoreleasepool {
            const MTLPixelFormat format = formats[f].f;
            BOOL halves = format == MTLPixelFormatR16Float || format == MTLPixelFormatRG16Float || format == MTLPixelFormatRGBA16Float;
            BOOL floats = format == MTLPixelFormatR32Float || format == MTLPixelFormatRG32Float || format == MTLPixelFormatRGBA32Float;
            id<MTLTexture> plain = texture(format, 5, 1), array = texture(format, 5, 3);
            fill(plain, formats[f].bytes, halves, floats), fill(array, formats[f].bytes, halves, floats);
            for (int swizzled = 0; swizzled < 2; swizzled++) {
                MTLTextureSwizzleChannels z = swizzled ? MTLTextureSwizzleChannelsMake(MTLTextureSwizzleAlpha, MTLTextureSwizzleOne, MTLTextureSwizzleRed, MTLTextureSwizzleZero)
                                                       : MTLTextureSwizzleChannelsMake(MTLTextureSwizzleRed, MTLTextureSwizzleGreen, MTLTextureSwizzleBlue, MTLTextureSwizzleAlpha);
                id<MTLTexture> v[4];
                for (int i = 0; i < 4; i++) {
                    id<MTLTexture> of = i < 2 ? plain : array;
                    v[i] = [of newTextureViewWithPixelFormat:format textureType:of.textureType levels:NSMakeRange(0, 5) slices:NSMakeRange(0, of.arrayLength) swizzle:z];
                }
                for (int mode = 0; mode < 6; mode++)
                    for (int filter = 0; filter < 8; filter++)
                        for (int pixels = 0; pixels < 2; pixels++) @autoreleasepool {
                            static const MTLSamplerAddressMode modes[6] = {MTLSamplerAddressModeClampToEdge, MTLSamplerAddressModeRepeat, MTLSamplerAddressModeMirrorRepeat,
                                                                           MTLSamplerAddressModeMirrorClampToEdge, MTLSamplerAddressModeClampToZero, MTLSamplerAddressModeClampToBorderColor};
                            if (pixels && ((modes[mode] != MTLSamplerAddressModeClampToEdge && modes[mode] != MTLSamplerAddressModeClampToZero) || filter >= 2 || (filter & 1)))
                                continue;        /* (coordinates in pixels go with those only) */
                            MTLSamplerDescriptor *d = [[MTLSamplerDescriptor alloc] init];
                            d.sAddressMode = d.tAddressMode = modes[mode], d.minFilter = (filter & 1) ^ (filter == 7 || filter == 2), d.magFilter = filter & 1;
                            d.mipFilter = filter / 2 > 2 ? 2 : filter / 2, d.normalizedCoordinates = !pixels, d.supportArgumentBuffers = YES, d.lodMinClamp = filter == 5 ? 1.3f : 0;
                            NSString *name = [NSString stringWithFormat:@"format %lu, swizzled %d, mode %d, filter %d, in pixels %d", (unsigned long)format, swizzled, mode, filter, pixels];
                            id<MTLBuffer> two = [dev newBufferWithLength:encoder.encodedLength options:0];
                            [encoder setArgumentBuffer:two offset:0];
                            [encoder setTexture:v[0] atIndex:0], [encoder setTexture:v[1] atIndex:1], [encoder setTexture:v[2] atIndex:2], [encoder setTexture:v[3] atIndex:3];
                            [encoder setSamplerState:[dev newSamplerStateWithDescriptor:d] atIndex:6];
                            for (int k = 0; k < 4; k++) {
                                if (k == 3 && (mode || filter))
                                    continue;
                                memset(out[0].contents, 0, out[0].length), memset(out[1].contents, 0, out[1].length);
                                for (uint32_t views = 0; views < 2; views++)
                                    run(pipelines[k], two, coordinates[pixels], out[views], views, @[ v[0], v[1], v[2], v[3] ]);
                                compare(name, names[k], out[0].contents, out[1].contents, out[0].length);
                            }
                        }
            }
            if (format == MTLPixelFormatRGB9E5Float || format == MTLPixelFormatR8Unorm_sRGB || format == MTLPixelFormatB5G6R5Unorm)
                continue;                        /* (which shaders don't write) */
            NSUInteger n = 37 * 21 * formats[f].bytes;
            NSMutableData *all[2] = {[NSMutableData dataWithLength:n], [NSMutableData dataWithLength:n]};
            for (uint32_t views = 0; views < 2; views++) {
                id<MTLTexture> to = texture(format, 1, 1), other = [to newTextureViewWithPixelFormat:format];
                [to replaceRegion:MTLRegionMake2D(0, 0, 37, 21) mipmapLevel:0 withBytes:all[views].bytes bytesPerRow:37 * formats[f].bytes];
                id<MTLBuffer> two = [dev newBufferWithLength:encoder.encodedLength options:0];
                [encoder setArgumentBuffer:two offset:0];
                [encoder setTexture:to atIndex:4], [encoder setTexture:other atIndex:5];
                run(pipelines[4], two, coordinates[0], out[0], views, @[ to, other ]);
                [to getBytes:all[views].mutableBytes bytesPerRow:37 * formats[f].bytes fromRegion:MTLRegionMake2D(0, 0, 37, 21) mipmapLevel:0];
            }
            compare([NSString stringWithFormat:@"format %lu", (unsigned long)format], names[4], all[0].bytes, all[1].bytes, n);
        }
        drawing();
        printf("%u of %u comparisons differ, %u are of nothing but zeros\n", wrong, total, empty);
    }
    return wrong || empty;
}
