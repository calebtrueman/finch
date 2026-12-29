/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The software device takes a wave's texels at once when all threads use the same texture, and one by one when they don't. Both must give the same bits:
 * here every kernel runs with one texture and with two that are views of it, taken in turn. Coordinates lie inside, outside, far away and nowhere.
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
        printf("%u of %u comparisons differ, %u are of nothing but zeros\n", wrong, total, empty);
    }
    return wrong || empty;
}
