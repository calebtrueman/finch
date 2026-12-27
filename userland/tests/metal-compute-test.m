/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-metal-compute-test: compute kernels (metal-compute-test.metal, compiled into this
 * program when it's built), run on Apple's Metal and on Finch's software device (it asks for
 * it) and compared: arithmetic, control flow, threadgroups, atomics, SIMD groups, function
 * constants, argument buffers, textures and samplers, and what reflection says of them.
 * What the GPU only gets right to a few digits is checked here against the C library's.
 */
#import <Metal/Metal.h>
#include <dlfcn.h>
#include <mach-o/getsect.h>
#include <math.h>
#include <simd/simd.h>

extern const struct mach_header_64 _mh_execute_header;
static id<MTLDevice> dev;
static id<MTLCommandQueue> queue;
static id<MTLLibrary> library;

static uint32_t
sum(const void *bytes, size_t length)
{
    uint32_t h = 2166136261u;
    for (size_t i = 0; i < length; i++)
        h = (h ^ ((const uint8_t *)bytes)[i]) * 16777619u;
    return h;
}
static id<MTLComputePipelineState>
pipeline(NSString *name, MTLFunctionConstantValues *values)
{
    NSError *error = nil;
    id<MTLFunction> f = values ? [library newFunctionWithName:name constantValues:values error:&error] : [library newFunctionWithName:name];
    id<MTLComputePipelineState> p = f ? [dev newComputePipelineStateWithFunction:f error:&error] : nil;
    if (!p)
        printf("%s: no pipeline: %s\n", name.UTF8String, error.localizedDescription.UTF8String);
    return p;
}
static id<MTLBuffer> buffer(size_t length) { return [dev newBufferWithLength:length options:0]; }
static id<MTLBuffer> bytes(const void *b, size_t length) { return [dev newBufferWithBytes:b length:length options:0]; }

static void
run(id<MTLComputePipelineState> p, MTLSize threads, MTLSize group, void (^set)(id<MTLComputeCommandEncoder>))
{
    if (!p)
        return;
    id<MTLCommandBuffer> c = [queue commandBuffer];
    id<MTLComputeCommandEncoder> e = [c computeCommandEncoder];
    [e setComputePipelineState:p];
    set(e);
    [e dispatchThreads:threads threadsPerThreadgroup:group];
    [e endEncoding];
    [c commit];
    [c waitUntilCompleted];
    if (c.status != MTLCommandBufferStatusCompleted)
        printf("status %lu: %s\n", (unsigned long)c.status, c.error.localizedDescription.UTF8String);
}
static void
row(const char *name, int i, const uint32_t *v, int n)
{
    printf("%s %d:", name, i);
    for (int k = 0; k < n; k++)
        printf(" %x", v[k]);
    puts("");
}
static void
floats(const char *name, int i, const float *v, int n)
{
    printf("%s %d:", name, i);
    for (int k = 0; k < n; k++)
        printf(" %.3f", fabsf(v[k]) < 0.0005f ? 0.0f : v[k]);
    puts("");
}

/* --- numbers --- */

static void
numbers(void)
{
    puts("--- numbers");
    simd_int4 ints[] = {{5, 3, 2, 0}, {-7, 2, 100, 0}, {INT_MAX, 1, -1, 0}, {INT_MIN, 31, 7, 0}, {123456789, -987654, 4321, 0}, {0, 0, 0, 0}, {-1, -1, 1, 0}, {70000, 40000, -40000, 0}};
    id<MTLBuffer> in = bytes(ints, sizeof ints), out = buffer(64 * 4 * 8);
    run(pipeline(@"integers", nil), MTLSizeMake(8, 1, 1), MTLSizeMake(8, 1, 1), ^(id<MTLComputeCommandEncoder> e) { [e setBuffer:in offset:0 atIndex:0], [e setBuffer:out offset:0 atIndex:1]; });
    for (int i = 0; i < 8; i++)
        row("integers", i, (uint32_t *)out.contents + i * 64, 62);

    simd_float4 reals[] = {{1.5f, -2.25f, 3, 4}, {-1.5f, 2.5f, 0.5f, 0.1f}, {2.5f, 2.5f, -7, 200}, {-0.75f, 1024, 33.3f, -1}, {100000.5f, 0.001f, 1, 2}, {0, 0, 0, 0}, {-3.999f, 7.1f, 8, 1e10f}, {0.4999f, -9, 6.6f, 3}};
    in = bytes(reals, sizeof reals);
    run(pipeline(@"exact", nil), MTLSizeMake(8, 1, 1), MTLSizeMake(8, 1, 1), ^(id<MTLComputeCommandEncoder> e) { [e setBuffer:in offset:0 atIndex:0], [e setBuffer:out offset:0 atIndex:1]; });
    for (int i = 0; i < 8; i++)
        row("exact", i, (uint32_t *)out.contents + i * 64, 46);

    simd_float2 points[40];
    for (int i = 0; i < 40; i++)
        points[i] = (simd_float2){(float)(i - 20) * 0.37f, (float)(i % 7) * 0.8f - 2.1f};
    in = bytes(points, sizeof points), out = buffer(48 * 4 * 40);
    run(pipeline(@"functions", nil), MTLSizeMake(40, 1, 1), MTLSizeMake(40, 1, 1), ^(id<MTLComputeCommandEncoder> e) { [e setBuffer:in offset:0 atIndex:0], [e setBuffer:out offset:0 atIndex:1]; });
    float worst[48] = {0};
    int bad = 0;
    for (int i = 0; i < 40; i++) {
        double a = points[i].x, b = points[i].y, p = fabs(a) + 0.01, u = fmin(fmax(a / 8, -1), 1), t = fmin(fmax((a + 2) / 5, 0), 1), n = sqrt(a * a + b * b + 1);
        double want[] = {sin(a), cos(a), tan(u), asin(u), acos(u), atan(a), atan2(a, b), sinh(u), cosh(u), tanh(u), asinh(a), acosh(p + 1), atanh(u * 0.9), exp(u), exp2(u), pow(10, u),
                         log(p), log2(p), log10(p), pow(p, b), pow(p, b), sqrt(p), 1 / sqrt(p), fmod(a, 1.7f), sin(u * M_PI), cos(u * M_PI), tan(u * 0.4 * M_PI), a + (b - a) * 0.3, t * t * (3 - 2 * t), a / (p + 1),
                         n, sqrt((a - 1) * (a - 1) + (b - 2) * (b - 2)), a / n, 2 * a * b + a + b, -b, 3 * a - b, sin(a), exp(u), pow(p, b), sin(u), sqrt(p), sin(a), cos(a)};
        for (int k = 0; k < 43; k++) {
            float got = ((float *)out.contents)[i * 48 + k], off = fabsf((float)(got - want[k])) / fmaxf(1, fabsf((float)want[k]));
            if (!(off <= worst[k]))
                worst[k] = off;
        }
    }
    for (int k = 0; k < 43; k++)
        if (!(worst[k] < (k == 39 || k == 40 ? 0.002f : 2e-5f)))
            printf("function %d is off by %g\n", k, worst[k]), bad++;
    printf("functions wrong: %d\n", bad);

    simd_float4 packed[] = {{0, 0.25f, 0.5f, 1}, {-1, 1.5f, 0.1f, 0.9f}, {0.3f, 0.6f, -0.4f, 0.7f}, {1, 1, 1, 0.333f}};
    in = bytes(packed, sizeof packed), out = buffer(24 * 4 * 4);
    run(pipeline(@"packs", nil), MTLSizeMake(4, 1, 1), MTLSizeMake(4, 1, 1), ^(id<MTLComputeCommandEncoder> e) { [e setBuffer:in offset:0 atIndex:0], [e setBuffer:out offset:0 atIndex:1]; });
    for (int i = 0; i < 4; i++)
        row("packs", i, (uint32_t *)out.contents + i * 24, 16);
}

/* --- threads --- */

static void
threads(void)
{
    puts("--- threads");
    id<MTLBuffer> out = buffer(200 * 32);
    run(pipeline(@"ways", nil), MTLSizeMake(200, 1, 1), MTLSizeMake(100, 1, 1), ^(id<MTLComputeCommandEncoder> e) { [e setBuffer:out offset:0 atIndex:0]; });
    for (int i = 0; i < 200; i += i < 40 ? 1 : 23)
        row("ways", i, (uint32_t *)out.contents + i * 8, 8);
    printf("ways %x\n", sum(out.contents, 200 * 32));

    size_t size = 10 * 7 * 3 * 144;
    out = buffer(size);
    memset(out.contents, 0xee, size);
    run(pipeline(@"ids", nil), MTLSizeMake(10, 7, 3), MTLSizeMake(6, 4, 2), ^(id<MTLComputeCommandEncoder> e) { [e setBuffer:out offset:0 atIndex:0]; });
    for (int i = 0; i < 210; i += 19)
        row("ids", i, (uint32_t *)out.contents + i * 36, 36);

    uint32_t values[300];
    for (int i = 0; i < 300; i++)
        values[i] = (uint32_t)(i * 7 % 23);
    id<MTLBuffer> in = bytes(values, sizeof values);
    out = buffer(sizeof values);
    id<MTLComputePipelineState> p = pipeline(@"groups", nil);
    printf("groups: %lu threads at once, up to %lu, %lu bytes\n", p.threadExecutionWidth, p.maxTotalThreadsPerThreadgroup, p.staticThreadgroupMemoryLength);
    run(p, MTLSizeMake(300, 1, 1), MTLSizeMake(64, 1, 1), ^(id<MTLComputeCommandEncoder> e) {
      [e setBuffer:in offset:0 atIndex:0], [e setBuffer:out offset:0 atIndex:1], [e setThreadgroupMemoryLength:256 atIndex:0];
    });
    for (int i = 0; i < 300; i += 37)
        row("groups", i, (uint32_t *)out.contents + i, 4);
    printf("groups %x\n", sum(out.contents, sizeof values));

    /* The same by groups, whose number is in a buffer that a blit before it fills. */
    uint32_t counts[] = {9, 4, 1, 1};
    id<MTLBuffer> from = bytes(counts, 16), indirect = buffer(16);
    memset(out.contents, 0, sizeof values);
    id<MTLCommandBuffer> c = [queue commandBuffer];
    id<MTLBlitCommandEncoder> b = [c blitCommandEncoder];
    [b copyFromBuffer:from sourceOffset:0 toBuffer:indirect destinationOffset:0 size:16];
    [b endEncoding];
    id<MTLComputeCommandEncoder> e = [c computeCommandEncoderWithDispatchType:MTLDispatchTypeConcurrent];
    [e setComputePipelineState:p];
    [e setBytes:values length:sizeof values atIndex:0], [e setBuffer:out offset:0 atIndex:1], [e setThreadgroupMemoryLength:256 atIndex:0];
    [e dispatchThreadgroupsWithIndirectBuffer:indirect indirectBufferOffset:4 threadsPerThreadgroup:MTLSizeMake(50, 1, 1)];
    [e memoryBarrierWithScope:MTLBarrierScopeBuffers];
    [e setBufferOffset:800 atIndex:1];
    [e dispatchThreadgroups:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(33, 1, 1)];
    [e endEncoding];
    [c commit], [c waitUntilCompleted];
    printf("indirect %x\n", sum(out.contents, sizeof values));

    uint32_t start[9] = {0, 0, ~0u, 0, 0, 0, ~0u, 0, 1};
    int32_t ends[2] = {0, 0};
    float zero = 0;
    id<MTLBuffer> u = bytes(start, sizeof start), s = bytes(ends, 8), f = bytes(&zero, 4), seen = buffer(5000 * 4);
    run(pipeline(@"atomics", nil), MTLSizeMake(5000, 1, 1), MTLSizeMake(128, 1, 1), ^(id<MTLComputeCommandEncoder> x) {
      [x setBuffer:u offset:0 atIndex:0], [x setBuffer:s offset:0 atIndex:1], [x setBuffer:f offset:0 atIndex:2], [x setBuffer:seen offset:0 atIndex:3];
    });
    row("atomics", 0, u.contents, 9);
    row("atomics", 1, s.contents, 2);
    printf("atomics %g, all seen %d\n", *(float *)f.contents, sum(seen.contents, 5000 * 4) == ({ uint32_t *one = malloc(20000); for (int i = 0; i < 5000; i++) one[i] = 1; uint32_t h = sum(one, 20000); free(one); h; }));

    float x[50];
    for (int i = 0; i < 50; i++)
        x[i] = (float)((i * 5) % 11) - 1.5f;
    in = bytes(x, sizeof x), out = buffer(50 * 160);
    run(pipeline(@"together", nil), MTLSizeMake(50, 1, 1), MTLSizeMake(50, 1, 1), ^(id<MTLComputeCommandEncoder> y) { [y setBuffer:in offset:0 atIndex:0], [y setBuffer:out offset:0 atIndex:1]; });
    for (int i = 0; i < 32; i++)
        floats("together", i, (float *)out.contents + i * 40, 36);
}

/* --- what's given to a kernel --- */

struct inner { simd_float2 a; int b[3]; };
struct outer { struct inner one; float packed[3]; bool flag; simd_uchar4 bytes; simd_half3 h; uint64_t l; simd_float4x4 m; struct inner many[2]; };

static void
given(void)
{
    puts("--- given");
    struct outer o[5];
    memset(o, 0, sizeof o);
    for (int i = 0; i < 5; i++) {
        o[i].one.a = i, o[i].one.b[1] = i, o[i].packed[0] = i, o[i].packed[1] = 1, o[i].packed[2] = 2.5f, o[i].flag = i & 1, o[i].bytes = (simd_uchar4){1, 2, 3, 250}, o[i].l = (uint64_t)i << 33;
        o[i].m = matrix_identity_float4x4, o[i].m.columns[2].x = 3;
    }
    struct inner c = {{1, 2}, {10, 20, 30}};
    id<MTLBuffer> io = bytes(o, sizeof o), sizes = buffer(12);
    run(pipeline(@"structs", nil), MTLSizeMake(5, 1, 1), MTLSizeMake(5, 1, 1), ^(id<MTLComputeCommandEncoder> e) {
      [e setBuffer:io offset:0 atIndex:0], [e setBytes:&c length:sizeof c atIndex:1], [e setBuffer:sizes offset:0 atIndex:2];
    });
    row("sizes", (int)sizeof(struct outer), sizes.contents, 3);
    for (int i = 0; i < 5; i++) {
        struct outer *r = (struct outer *)io.contents + i;
        printf("struct %d: %g %g %d %d %d, %g %g %g, %d, %d %d %d %d, %g %g %g, %llx, %g %g, %g %d\n", i, r->one.a.x, r->one.a.y, r->one.b[0], r->one.b[1], r->one.b[2], r->packed[0], r->packed[1], r->packed[2],
               r->flag, r->bytes.x, r->bytes.y, r->bytes.z, r->bytes.w, (float)r->h.x, (float)r->h.y, (float)r->h.z, r->l, r->m.columns[0].x, r->m.columns[2].x, r->many[i & 1].a.y, r->many[1].b[1]);
    }

    /* Function constants. */
    for (int way = 0; way < 4; way++) {
        MTLFunctionConstantValues *v = [MTLFunctionConstantValues new];
        bool wanted = way & 1;
        float scale = 1.5f;
        simd_int2 pair = {4, 9};
        [v setConstantValue:&wanted type:MTLDataTypeBool atIndex:0];
        [v setConstantValue:&scale type:MTLDataTypeFloat withName:@"scale"];
        if (way & 2)
            [v setConstantValues:&pair type:MTLDataTypeInt2 withRange:NSMakeRange(2, 1)];
        id<MTLBuffer> out = buffer(16), more = buffer(16);
        float less = 0.25f;
        run(pipeline(@"constants", v), MTLSizeMake(4, 1, 1), MTLSizeMake(4, 1, 1), ^(id<MTLComputeCommandEncoder> e) {
          [e setBuffer:out offset:0 atIndex:0];
          if (wanted)
              [e setBuffer:more offset:0 atIndex:1];
          if (way == 3)
              [e setBytes:&less length:4 atIndex:2];
        });
        floats("constants", way, out.contents, 4), floats("more", way, more.contents, 4);
    }
}

static MTLTextureDescriptor *
descriptor(MTLTextureType type, MTLPixelFormat format, NSUInteger w, NSUInteger h, NSUInteger d, NSUInteger layers, NSUInteger levels)
{
    MTLTextureDescriptor *t = [MTLTextureDescriptor new];
    t.textureType = type, t.pixelFormat = format, t.width = w, t.height = h, t.depth = d, t.arrayLength = layers, t.mipmapLevelCount = levels;
    t.storageMode = MTLStorageModeShared;
    t.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    if (format == MTLPixelFormatR32Uint)
        t.usage |= MTLTextureUsageShaderAtomic;
    return t;
}
/* With something different in each texel. */
static id<MTLTexture>
filled(MTLTextureDescriptor *d, int kind)
{
    id<MTLTexture> t = [dev newTextureWithDescriptor:d];
    NSUInteger slices = d.arrayLength * (d.textureType == MTLTextureTypeCube || d.textureType == MTLTextureTypeCubeArray ? 6 : 1);
    size_t texel = kind == 'f' ? 4 : kind == 'v' ? 16 : 4;
    for (NSUInteger s = 0; s < slices; s++)
        for (NSUInteger l = 0; l < d.mipmapLevelCount; l++) {
            NSUInteger w = MAX(d.width >> l, 1u), h = MAX(d.height >> l, 1u), z = MAX(d.depth >> l, 1u);
            uint8_t *p = calloc(w * h * z, texel);
            for (NSUInteger i = 0; i < w * h * z; i++) {
                uint32_t v = (uint32_t)(i * 2654435761u + s * 40503u + l * 77777u) ^ (uint32_t)(i << 13);
                if (kind == 'f')
                    ((float *)p)[i] = (float)(v >> 24) / 256;
                else if (kind == 'v')
                    for (int k = 0; k < 4; k++)
                        ((float *)p)[i * 4 + k] = (float)(v >> (k * 8) & 0xff) / 64 - 1;
                else
                    ((uint32_t *)p)[i] = v;
            }
            [t replaceRegion:d.textureType == MTLTextureType3D ? MTLRegionMake3D(0, 0, 0, w, h, z) : MTLRegionMake2D(0, 0, w, h) mipmapLevel:l slice:s withBytes:p
                 bytesPerRow:d.textureType == MTLTextureType1D ? 0 : w * texel bytesPerImage:d.textureType == MTLTextureType3D ? w * h * texel : 0];
            free(p);
        }
    return t;
}
static id<MTLTexture> plain(NSUInteger w, NSUInteger h) { return filled(descriptor(MTLTextureType2D, MTLPixelFormatRGBA8Unorm, w, h, 1, 1, 1), 'c'); }

struct where { simd_float4 at; float level, slice, reference, bias; };

static void
textures(void)
{
    puts("--- textures");
    id<MTLTexture> in = plain(5, 4), out = [dev newTextureWithDescriptor:descriptor(MTLTextureType2D, MTLPixelFormatRGBA16Float, 5, 4, 1, 1, 1)],
                   count = filled(descriptor(MTLTextureType2D, MTLPixelFormatR32Uint, 5, 4, 1, 1, 1), 'c');
    run(pipeline(@"copies", nil), MTLSizeMake(5, 4, 1), MTLSizeMake(5, 1, 1), ^(id<MTLComputeCommandEncoder> e) { [e setTexture:in atIndex:0], [e setTexture:out atIndex:1], [e setTexture:count atIndex:2]; });
    uint32_t texels[40];
    [out getBytes:texels bytesPerRow:40 fromRegion:MTLRegionMake2D(0, 0, 5, 4) mipmapLevel:0];
    row("copies", 0, texels, 40);
    [count getBytes:texels bytesPerRow:20 fromRegion:MTLRegionMake2D(0, 0, 5, 4) mipmapLevel:0];
    row("copies", 1, texels, 20);

    id<MTLTexture> t2 = filled(descriptor(MTLTextureType2D, MTLPixelFormatRGBA32Float, 16, 8, 1, 1, 4), 'v'), t3 = filled(descriptor(MTLTextureType3D, MTLPixelFormatRGBA32Float, 6, 5, 4, 1, 2), 'v'),
                   tc = filled(descriptor(MTLTextureTypeCube, MTLPixelFormatRGBA32Float, 8, 8, 1, 1, 1), 'v'), tca = filled(descriptor(MTLTextureTypeCubeArray, MTLPixelFormatRGBA32Float, 4, 4, 1, 2, 1), 'v'),
                   ta = filled(descriptor(MTLTextureType2DArray, MTLPixelFormatRGBA32Float, 6, 6, 1, 3, 1), 'v'), t1 = filled(descriptor(MTLTextureType1D, MTLPixelFormatRGBA32Float, 9, 1, 1, 1, 1), 'v'),
                   depth = filled(descriptor(MTLTextureType2D, MTLPixelFormatDepth32Float, 6, 6, 1, 1, 1), 'f');
    id<MTLBuffer> o = buffer(64 * 160);
    run(pipeline(@"sizes", nil), MTLSizeMake(1, 1, 1), MTLSizeMake(1, 1, 1), ^(id<MTLComputeCommandEncoder> e) {
      [e setTexture:t2 atIndex:0], [e setTexture:t3 atIndex:1], [e setTexture:tca atIndex:2], [e setTexture:t1 atIndex:3], [e setTexture:ta atIndex:4], [e setBuffer:o offset:0 atIndex:0];
    });
    row("sizes", 0, o.contents, 13);

    struct where w[24];
    for (int i = 0; i < 24; i++)
        w[i] = (struct where){{(float)i * 0.17f - 1.03f, (float)(i * 5 % 24) * 0.11f - 0.7f, (float)(i % 5) * 0.09f + 0.01f, (float)(i % 3) * 0.2f + 0.02f}, (float)(i % 8) * 0.45f, (float)(i % 4), (float)(i % 6) / 6, 0};
    id<MTLBuffer> where = bytes(w, sizeof w);
    id<MTLComputePipelineState> samples = pipeline(@"samples", nil);
    static const MTLSamplerAddressMode modes[] = {MTLSamplerAddressModeClampToEdge, MTLSamplerAddressModeRepeat, MTLSamplerAddressModeMirrorRepeat, MTLSamplerAddressModeMirrorClampToEdge,
                                                  MTLSamplerAddressModeClampToZero, MTLSamplerAddressModeClampToBorderColor};
    for (int m = 0; m < 12; m++) {
        MTLSamplerDescriptor *s = [MTLSamplerDescriptor new];
        s.sAddressMode = modes[m % 6], s.tAddressMode = modes[(m + m / 6) % 6];
        s.minFilter = m >= 3 ? MTLSamplerMinMagFilterLinear : MTLSamplerMinMagFilterNearest, s.magFilter = m % 3 ? MTLSamplerMinMagFilterLinear : MTLSamplerMinMagFilterNearest;
        s.mipFilter = m % 3 == 0 ? MTLSamplerMipFilterNotMipmapped : m % 3 == 1 ? MTLSamplerMipFilterNearest : MTLSamplerMipFilterLinear;
        s.borderColor = m % 2 ? MTLSamplerBorderColorOpaqueWhite : MTLSamplerBorderColorOpaqueBlack;
        if (m == 7)
            s.lodMinClamp = 0.5f, s.lodMaxClamp = 1.25f;
        id<MTLSamplerState> state = [dev newSamplerStateWithDescriptor:s];
        run(samples, MTLSizeMake(24, 1, 1), MTLSizeMake(24, 1, 1), ^(id<MTLComputeCommandEncoder> e) { [e setTexture:t2 atIndex:0], [e setSamplerState:state atIndex:0], [e setBuffer:where offset:0 atIndex:0], [e setBuffer:o offset:0 atIndex:1]; });
        for (int i = 0; i < 24; i += 1)
            printf("sampler %d ", m), floats("samples", i, (float *)o.contents + i * 16, 16);
    }

    id<MTLBuffer> texels8 = buffer(256);
    for (int i = 0; i < 256; i++)
        ((uint8_t *)texels8.contents)[i] = (uint8_t)(i * 37);
    MTLTextureDescriptor *d = [MTLTextureDescriptor textureBufferDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:8 resourceOptions:0 usage:MTLTextureUsageShaderRead];
    id<MTLTexture> tb = [texels8 newTextureWithDescriptor:d offset:0 bytesPerRow:32];
    for (int linear = 0; linear < 2; linear++) {
        MTLSamplerDescriptor *s = [MTLSamplerDescriptor new];
        s.minFilter = s.magFilter = linear ? MTLSamplerMinMagFilterLinear : MTLSamplerMinMagFilterNearest;
        id<MTLSamplerState> one = [dev newSamplerStateWithDescriptor:s];
        s.compareFunction = MTLCompareFunctionGreaterEqual;
        id<MTLSamplerState> two = [dev newSamplerStateWithDescriptor:s];
        run(pipeline(@"shapes", nil), MTLSizeMake(24, 1, 1), MTLSizeMake(24, 1, 1), ^(id<MTLComputeCommandEncoder> e) {
          id<MTLTexture> all[] = {t3, tc, ta, t1, tca, depth, tb};
          [e setTextures:all withRange:NSMakeRange(0, 7)], [e setSamplerState:one atIndex:0], [e setSamplerState:two atIndex:1], [e setBuffer:where offset:0 atIndex:0], [e setBuffer:o offset:0 atIndex:1];
        });
        for (int i = 0; i < 24; i++)
            printf("linear %d ", linear), floats("shapes", i, (float *)o.contents + i * 40, 40);
    }

    id<MTLTexture> w3 = [dev newTextureWithDescriptor:descriptor(MTLTextureType3D, MTLPixelFormatRGBA8Snorm, 4, 4, 2, 1, 1)], wa = [dev newTextureWithDescriptor:descriptor(MTLTextureType2DArray, MTLPixelFormatRGBA8Unorm_sRGB, 4, 4, 1, 2, 1)],
                   at = [dev newTextureWithDescriptor:descriptor(MTLTextureType2D, MTLPixelFormatR32Uint, 4, 1, 1, 1, 1)], wi = [dev newTextureWithDescriptor:descriptor(MTLTextureType2D, MTLPixelFormatRGBA8Sint, 4, 4, 1, 1, 1)];
    uint32_t clear[4] = {0};
    [at replaceRegion:MTLRegionMake2D(0, 0, 4, 1) mipmapLevel:0 withBytes:clear bytesPerRow:16];
    /* (its slices are only written in part) */
    uint32_t none[16] = {0};
    for (NSUInteger i = 0; i < 2; i++) {
        [w3 replaceRegion:MTLRegionMake3D(0, 0, i, 4, 4, 1) mipmapLevel:0 slice:0 withBytes:none bytesPerRow:16 bytesPerImage:64];
        [wa replaceRegion:MTLRegionMake2D(0, 0, 4, 4) mipmapLevel:0 slice:i withBytes:none bytesPerRow:16 bytesPerImage:64];
    }
    run(pipeline(@"writes", nil), MTLSizeMake(4, 4, 1), MTLSizeMake(4, 4, 1), ^(id<MTLComputeCommandEncoder> e) { [e setTexture:w3 atIndex:0], [e setTexture:wa atIndex:1], [e setTexture:at atIndex:2], [e setTexture:wi atIndex:3]; });
    uint32_t got[32];
    [w3 getBytes:got bytesPerRow:16 bytesPerImage:64 fromRegion:MTLRegionMake3D(0, 0, 0, 4, 4, 2) mipmapLevel:0 slice:0];
    row("writes", 3, got, 32);
    for (NSUInteger i = 0; i < 2; i++)
        [wa getBytes:got bytesPerRow:16 bytesPerImage:64 fromRegion:MTLRegionMake2D(0, 0, 4, 4) mipmapLevel:0 slice:i], row("writes", (int)i, got, 16);
    [at getBytes:got bytesPerRow:16 fromRegion:MTLRegionMake2D(0, 0, 4, 1) mipmapLevel:0], row("atomic", 0, got, 4);
    [wi getBytes:got bytesPerRow:16 fromRegion:MTLRegionMake2D(0, 0, 4, 4) mipmapLevel:0], row("signed", 0, got, 16);
}

static void
encoders(void)
{
    puts("--- argument encoders");
    id<MTLFunction> f = [library newFunctionWithName:@"arguments"];
    MTLAutoreleasedArgument about = nil;
    id<MTLArgumentEncoder> a = [f newArgumentEncoderWithBufferIndex:0 reflection:&about];
    printf("length %lu, alignment %lu, %s\n", a.encodedLength, a.alignment, about.name.UTF8String);
    float numbers[12];
    for (int i = 0; i < 12; i++)
        numbers[i] = i;
    struct inner in = {{0, 0}, {100, 200, 300}};
    id<MTLBuffer> n = bytes(numbers, sizeof numbers), inner = bytes(&in, sizeof in), args = buffer(a.encodedLength * 2 + 256), out = buffer(12 * 16);
    id<MTLTexture> t[] = {plain(4, 4), plain(4, 2), plain(4, 3), plain(4, 5), plain(5, 4), plain(4, 7)};
    id<MTLTexture> __strong *all = t;
    MTLSamplerDescriptor *s = [MTLSamplerDescriptor new];
    s.supportArgumentBuffers = YES;
    [a setArgumentBuffer:args startOffset:0 arrayElement:1];
    [a setBuffer:n offset:0 atIndex:0], [a setTexture:t[0] atIndex:2], [a setTextures:t + 1 withRange:NSMakeRange(3, 3)], [a setSamplerState:[dev newSamplerStateWithDescriptor:s] atIndex:8];
    *(float *)[a constantDataAtIndex:9] = 0.5f, [a setBuffer:inner offset:0 atIndex:10], *(simd_float4 *)[a constantDataAtIndex:11] = (simd_float4){1, 2, 3, 4};
    size_t stride = (a.encodedLength + a.alignment - 1) / a.alignment * a.alignment;
    run(pipeline(@"arguments", nil), MTLSizeMake(12, 1, 1), MTLSizeMake(12, 1, 1), ^(id<MTLComputeCommandEncoder> e) {
      [e setBuffer:args offset:stride atIndex:0], [e setBuffer:out offset:0 atIndex:1], [e setTextures:all + 4 withRange:NSMakeRange(3, 2)];
      [e useResource:n usage:MTLResourceUsageRead], [e useResource:inner usage:MTLResourceUsageRead], [e useResources:all count:4 usage:MTLResourceUsageRead];
    });
    for (int i = 0; i < 12; i++)
        floats("arguments", i, (float *)out.contents + i * 4, 4);

    MTLArgumentDescriptor *d[4];
    for (int i = 0; i < 4; i++)
        d[i] = [MTLArgumentDescriptor argumentDescriptor], d[i].index = (NSUInteger)i * 3;
    d[0].dataType = MTLDataTypePointer, d[1].dataType = MTLDataTypeTexture, d[1].textureType = MTLTextureType2D, d[1].arrayLength = 3, d[2].dataType = MTLDataTypeFloat3, d[3].dataType = MTLDataTypeSampler;
    a = [dev newArgumentEncoderWithArguments:@[ d[0], d[1], d[2], d[3] ]];
    printf("length %lu, alignment %lu\n", a.encodedLength, a.alignment);
}

/* --- reflection --- */

static void
type(int depth, MTLStructType *s)
{
    for (MTLStructMember *m in s.members) {
        printf("%*s%s: %lu at %lu, index %lu", depth * 2, "", m.name.UTF8String, (unsigned long)m.dataType, m.offset, m.argumentIndex);
        MTLArrayType *a = m.arrayType;
        if (a)
            printf(", %lu of %lu by %lu, %lu", a.arrayLength, (unsigned long)a.elementType, a.stride, a.argumentIndexStride);
        MTLPointerType *p = m.pointerType ?: a.elementPointerType;
        if (p)
            printf(", to %lu, %lu, %lu bytes by %lu, %d", (unsigned long)p.elementType, (unsigned long)p.access, p.dataSize, p.alignment, p.elementIsArgumentBuffer);
        MTLTextureReferenceType *t = m.textureReferenceType ?: a.elementTextureReferenceType;
        if (t)
            printf(", texture %lu %lu %lu %d", (unsigned long)t.textureDataType, (unsigned long)t.textureType, (unsigned long)t.access, t.isDepthTexture);
        puts("");
        MTLStructType *in = m.structType ?: a.elementStructType ?: p.elementStructType;
        if (in)
            type(depth + 1, in);
    }
}
static void
reflect(NSString *name, MTLFunctionConstantValues *v)
{
    MTLAutoreleasedComputePipelineReflection r = nil;
    NSError *error = nil;
    id<MTLFunction> f = v ? [library newFunctionWithName:name constantValues:v error:&error] : [library newFunctionWithName:name];
    printf("%s %s, %lu\n", name.UTF8String, f.name.UTF8String, (unsigned long)f.functionType);
    [dev newComputePipelineStateWithFunction:f options:MTLPipelineOptionBindingInfo | MTLPipelineOptionBufferTypeInfo reflection:&r error:&error];
    printf("%lu bindings, %lu arguments\n", r.bindings.count, r.arguments.count);
    NSArray *bindings = [r.bindings sortedArrayUsingComparator:^(id<MTLBinding> a, id<MTLBinding> b) { return a.type != b.type ? [@(a.type) compare:@(b.type)] : [@(a.index) compare:@(b.index)]; }];
    for (id<MTLBinding> b in bindings) {
        printf(" %s: %ld at %lu, access %lu, used %d, argument %d", b.name.UTF8String, (long)b.type, b.index, (unsigned long)b.access, b.isUsed, b.isArgument);
        if ([b conformsToProtocol:@protocol(MTLBufferBinding)]) {
            id<MTLBufferBinding> x = (id)b;
            printf(", %lu bytes by %lu of %lu, to %lu\n", x.bufferDataSize, x.bufferAlignment, (unsigned long)x.bufferDataType, (unsigned long)x.bufferPointerType.elementType);
            type(2, x.bufferStructType);
        } else if ([b conformsToProtocol:@protocol(MTLTextureBinding)]) {
            id<MTLTextureBinding> x = (id)b;
            printf(", texture %lu of %lu, depth %d, %lu\n", (unsigned long)x.textureType, (unsigned long)x.textureDataType, x.isDepthTexture, x.arrayLength);
        } else if ([b conformsToProtocol:@protocol(MTLThreadgroupBinding)]) {
            id<MTLThreadgroupBinding> x = (id)b;
            printf(", threadgroup %lu by %lu\n", x.threadgroupMemoryDataSize, x.threadgroupMemoryAlignment);
        } else
            puts("");
    }
}
static void
reflection(void)
{
    puts("--- reflection");
    printf("%s\n", [[library.functionNames sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@" "].UTF8String);
    reflect(@"structs", nil), reflect(@"arguments", nil), reflect(@"groups", nil), reflect(@"shapes", nil);
    MTLFunctionConstantValues *v = [MTLFunctionConstantValues new];
    bool no = false;
    float one = 1;
    [v setConstantValue:&no type:MTLDataTypeBool atIndex:0], [v setConstantValue:&one type:MTLDataTypeFloat atIndex:1];
    reflect(@"constants", v);
    NSDictionary<NSString *, MTLFunctionConstant *> *c = [library newFunctionWithName:@"constants"].functionConstantsDictionary;
    for (NSString *name in [c.allKeys sortedArrayUsingSelector:@selector(compare:)])
        printf("constant %s: %lu at %lu, required %d\n", c[name].name.UTF8String, (unsigned long)c[name].type, c[name].index, c[name].required);
}

/* --- what goes wrong --- */

static void
wrong(void)
{
    puts("--- wrong");
    NSError *error = nil;
    printf("%d\n", [library newFunctionWithName:@"nobody"] == nil);
    printf("%d", [library newFunctionWithName:@"nobody" constantValues:[MTLFunctionConstantValues new] error:&error] == nil);
    printf(" %s %ld\n", error.domain.UTF8String, (long)error.code);
    error = nil;
    printf("%d", [dev newLibraryWithData:dispatch_data_create("nonsense, at length: it's not a library", 38, NULL, NULL) error:&error] == nil);
    printf(" %s %ld\n", error.domain.UTF8String, (long)error.code);
    error = nil;
    printf("%d", [dev newLibraryWithURL:[NSURL fileURLWithPath:@"/nowhere/x.metallib"] error:&error] == nil);
    printf(" %s %ld\n", error.domain.UTF8String, (long)error.code);
    error = nil;
    printf("%d", [dev newDefaultLibraryWithBundle:NSBundle.mainBundle error:&error] == nil);
    printf(" %s %ld\n", error.domain.UTF8String, (long)error.code);
    printf("%d\n", [dev newDefaultLibrary] == nil);
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [dev newComputePipelineStateWithFunction:[library newFunctionWithName:@"ids"] completionHandler:^(id<MTLComputePipelineState> p, NSError *e) {
      printf("later %d %d\n", p != nil, e == nil);
      dispatch_semaphore_signal(done);
    }];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
}

int
main(int argc, char **argv)
{
    @autoreleasepool {
        setenv("FINCH_METAL_SOFTWARE", "1", 1);
        setvbuf(stdout, NULL, _IOLBF, 0);
        dev = MTLCreateSystemDefaultDevice();
        Dl_info info = {0};
        dladdr((const void *)MTLCreateSystemDefaultDevice, &info);
        printf("%s in %s\n", dev.name.UTF8String, info.dli_fname);
        if (!dev)
            return 1;
        queue = [dev newCommandQueue];
        /* Compiled for macOS 26, then for macOS 14; asked to ("source"), as it's compiled here and now. */
        BOOL source = argc > 1 && !strcmp(argv[1], "source");
        const char *const sections[] = {"__metallib", "__oldlib", "__source"};
        for (int i = source ? 2 : 0; i < (source ? 3 : 2); i++) {
            printf("=== %s\n", sections[i]);
            unsigned long size = 0;
            const uint8_t *data = getsectiondata(&_mh_execute_header, "__DATA", sections[i], &size);
            NSError *error = nil;
            library = source ? [dev newLibraryWithSource:[[NSString alloc] initWithBytes:data length:size encoding:NSUTF8StringEncoding] options:nil error:&error]
                             : [dev newLibraryWithData:dispatch_data_create(data, size, NULL, NULL) error:&error];
            if (!library) {
                printf("no library: %s\n", error.localizedDescription.UTF8String);
                return 1;
            }
            numbers();
            threads();
            given();
            encoders();
            textures();
            reflection();
            wrong();
        }
    }
    return 0;
}
