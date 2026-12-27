/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-metal-render-test: render pipelines (metal-render-test.metal, compiled into this program
 * when it's built), drawn off screen on Apple's Metal and on Finch's software device (it asks
 * for it) and compared, pixel by pixel where Metal says what a pixel is: which ones a triangle covers,
 * depth, stencil, blending, samples, clipping, attributes, instances, layers, views.
 * With a folder's name it leaves every image there; with "source", Metal compiles the shaders when it runs.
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
static const char *folder;
#define SIZE 64

struct in { simd_float4 at, color; };

static uint32_t
sum(const void *bytes, size_t length)
{
    uint32_t h = 2166136261u;
    for (size_t i = 0; i < length; i++)
        h = (h ^ ((const uint8_t *)bytes)[i]) * 16777619u;
    return h;
}
static id<MTLBuffer> bytes(const void *b, size_t length) { return [dev newBufferWithBytes:b length:length options:0]; }

static size_t
texel(MTLPixelFormat f)
{
    switch (f) {
    case MTLPixelFormatStencil8: case MTLPixelFormatR8Unorm: return 1;
    case MTLPixelFormatDepth16Unorm: case MTLPixelFormatR16Float: return 2;
    case MTLPixelFormatRGBA16Float: case MTLPixelFormatRGBA16Uint: return 8;
    case MTLPixelFormatRGBA32Float: return 16;
    default: return 4;
    }
}
static id<MTLTexture>
target(MTLPixelFormat f, NSUInteger samples, NSUInteger layers)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:f width:SIZE height:SIZE mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    d.storageMode = samples > 1 ? MTLStorageModePrivate : MTLStorageModeShared;
    d.sampleCount = samples, d.arrayLength = layers;
    d.textureType = samples > 1 ? MTLTextureType2DMultisample : layers > 1 ? MTLTextureType2DArray : MTLTextureType2D;
    return [dev newTextureWithDescriptor:d];
}

/* A sum of an image, and some of its pixels: floats to 3 places, for what's only right to a few digits. */
static void
show(const char *name, id<MTLTexture> t, BOOL exact)
{
    for (NSUInteger layer = 0; layer < t.arrayLength; layer++) {
        size_t size = texel(t.pixelFormat), row = SIZE * size;
        uint8_t *p = malloc(row * SIZE);
        [t getBytes:p bytesPerRow:row bytesPerImage:row * SIZE fromRegion:MTLRegionMake2D(0, 0, SIZE, SIZE) mipmapLevel:0 slice:layer];
        if (folder) {
            char path[1024];
            snprintf(path, sizeof path, "%s/%s.%lu.%lu", folder, name, layer, (unsigned long)t.pixelFormat);
            FILE *f = fopen(path, "w");
            if (f)
                fwrite(p, row, SIZE, f), fclose(f);
        }
        printf("%s %lu:", name, layer);
        if (exact)
            printf(" %08x", sum(p, row * SIZE));
        for (int i = 0; i < 12; i++) {
            int x = (i * 23 + 5) % SIZE, y = (i * 11 + 9) % SIZE;
            const uint8_t *at = p + (size_t)y * row + (size_t)x * size;
            if (t.pixelFormat == MTLPixelFormatDepth32Float || t.pixelFormat == MTLPixelFormatDepth16Unorm) {
                float z;
                uint16_t d;
                memcpy(&z, at, size == 4 ? 4 : 0), memcpy(&d, at, 2);
                printf(" %.3f", size == 4 ? z : (float)d / 65535);
            } else if (size == 16) {
                float v[4];
                memcpy(v, at, 16);
                printf(" (");
                for (int k = 0; k < 4; k++)
                    printf("%.3f%s", fabsf(v[k]) < 0.0005f ? 0.0f : v[k], k == 3 ? ")" : " ");
            } else {
                printf(" ");
                for (size_t k = 0; k < size; k++)
                    printf("%02x", at[size - 1 - k]);
            }
        }
        puts("");
        free(p);
    }
}

/* What a scene may change before it's drawn. */
typedef void (^Pipeline)(MTLRenderPipelineDescriptor *);
typedef void (^Pass)(MTLRenderPassDescriptor *);
typedef void (^Draw)(id<MTLRenderCommandEncoder>);

static id<MTLRenderPipelineState>
pipeline(NSString *vertex, NSString *fragment, MTLPixelFormat format, NSUInteger samples, Pipeline change)
{
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [library newFunctionWithName:vertex];
    d.fragmentFunction = fragment ? [library newFunctionWithName:fragment] : nil;
    d.colorAttachments[0].pixelFormat = format;
    d.rasterSampleCount = samples;
    if (change)
        change(d);
    NSError *error = nil;
    id<MTLRenderPipelineState> p = [dev newRenderPipelineStateWithDescriptor:d error:&error];
    if (!p)
        printf("no pipeline: %s\n", error.localizedDescription.UTF8String);
    return p;
}
static void
pass(id<MTLTexture> color, Pass change, Draw draw)
{
    MTLRenderPassDescriptor *d = [MTLRenderPassDescriptor new];
    d.colorAttachments[0].texture = color;
    d.colorAttachments[0].loadAction = MTLLoadActionClear, d.colorAttachments[0].storeAction = MTLStoreActionStore;
    d.colorAttachments[0].clearColor = MTLClearColorMake(0.25, 0.5, 0.75, 1);
    if (change)
        change(d);
    id<MTLCommandBuffer> b = [queue commandBuffer];
    id<MTLRenderCommandEncoder> e = [b renderCommandEncoderWithDescriptor:d];
    draw(e);
    [e endEncoding];
    [b commit], [b waitUntilCompleted];
    if (b.status != MTLCommandBufferStatusCompleted)
        printf("status %lu: %s\n", (unsigned long)b.status, b.error.localizedDescription.UTF8String);
}
/* Vertices in one color attachment. */
static id<MTLTexture>
simple(NSString *vertex, NSString *fragment, MTLPixelFormat format, MTLPrimitiveType type, const struct in *v, size_t count, Draw set)
{
    id<MTLTexture> t = target(format, 1, 1);
    id<MTLBuffer> b = bytes(v, count * sizeof *v);
    id<MTLRenderPipelineState> p = pipeline(vertex, fragment, format, 1, nil);
    if (!p)
        return t;
    pass(t, nil, ^(id<MTLRenderCommandEncoder> e) {
      [e setRenderPipelineState:p];
      [e setVertexBuffer:b offset:0 atIndex:0];
      if (set)
          set(e);
      [e drawPrimitives:type vertexStart:0 vertexCount:count];
    });
    return t;
}

static uint32_t seed;
static float
roll(void)
{
    seed = seed * 1664525 + 1013904223;
    return (float)(seed >> 8 & 0xffff) / 65536;
}

static const struct in big[3] = {{{-0.9f, -0.8f, 0.25f, 1}, {1, 0, 0, 1}}, {{0.8f, -0.6f, 0.5f, 1}, {0, 1, 0, 1}}, {{-0.1f, 0.9f, 0.75f, 1}, {0, 0, 1, 0.5f}}};
static const struct in cover[4] = {{{-1, -1, 0.5f, 1}, {0, 0, 0, 1}}, {{1, -1, 0.5f, 1}, {1, 0, 0.5f, 0.5f}}, {{-1, 1, 0.5f, 1}, {0, 1, 0.5f, 0.5f}}, {{1, 1, 0.5f, 1}, {1, 1, 1, 0}}};

/* --- which pixels --- */

static void
shapes(void)
{
    puts("--- shapes");
    show("triangle", simple(@"plain", @"numbered", MTLPixelFormatR32Uint, MTLPrimitiveTypeTriangle, big, 3, nil), YES);
    show("triangle-color", simple(@"plain", @"colored", MTLPixelFormatRGBA32Float, MTLPrimitiveTypeTriangle, big, 3, nil), NO);
    show("triangle-places", simple(@"plain", @"places", MTLPixelFormatRGBA32Float, MTLPrimitiveTypeTriangle, big, 3, nil), NO);
    show("triangle-corners", simple(@"plain", @"corners", MTLPixelFormatRGBA32Float, MTLPrimitiveTypeTriangle, big, 3, nil), NO);
    show("changes", simple(@"plain", @"changes", MTLPixelFormatRGBA32Float, MTLPrimitiveTypeTriangle, big, 3, nil), NO);
    show("cover", simple(@"plain", @"colored", MTLPixelFormatRGBA8Unorm, MTLPrimitiveTypeTriangleStrip, cover, 4, nil), NO);

    struct in v[600];
    for (int kind = 0; kind < 4; kind++) {
        seed = (uint32_t)kind + 3;
        for (int i = 0; i < 600; i++) {
            /* wherever; small ones; with corners in the middle of pixels; and in perspective, partly behind */
            float x = roll() * 2 - 1, y = roll() * 2 - 1;
            if (kind == 1 && i % 3)
                x = v[i - i % 3].at.x + roll() * 0.1f - 0.05f, y = v[i - i % 3].at.y + roll() * 0.1f - 0.05f;
            if (kind == 2)
                x = floorf(x * 32) / 32 + 1.0f / 64, y = floorf(y * 32) / 32 + 1.0f / 64;
            v[i].at = simd_make_float4(x, y, roll(), 1), v[i].color = simd_make_float4(roll(), roll(), roll(), roll());
            if (kind == 3)
                v[i].at = simd_make_float4(x * 3, y * 3, roll() * 2 - 0.5f, roll() * 2 - 0.5f);
        }
        char name[32];
        int count = kind == 3 ? 60 : 600;
        snprintf(name, sizeof name, "many-%d", kind);
        show(name, simple(@"plain", @"numbered", MTLPixelFormatR32Uint, MTLPrimitiveTypeTriangle, v, count, nil), YES);
        snprintf(name, sizeof name, "many-color-%d", kind);
        show(name, simple(@"plain", kind == 3 ? @"straight" : @"colored", MTLPixelFormatRGBA32Float, MTLPrimitiveTypeTriangle, v, count, nil), NO);
        snprintf(name, sizeof name, "many-strip-%d", kind);
        show(name, simple(@"plain", @"numbered", MTLPixelFormatR32Uint, MTLPrimitiveTypeTriangleStrip, v, 40, nil), YES);
    }
    for (int cull = 0; cull < 3; cull++)
        for (int winding = 0; winding < 2; winding++) {
            seed = 9;
            for (int i = 0; i < 60; i++)
                v[i].at = simd_make_float4(roll() * 2 - 1, roll() * 2 - 1, 0.5f, 1);
            char name[32];
            snprintf(name, sizeof name, "cull-%d-%d", cull, winding);
            show(name, simple(@"plain", @"numbered", MTLPixelFormatR32Uint, MTLPrimitiveTypeTriangle, v, 60, ^(id<MTLRenderCommandEncoder> e) {
                   [e setCullMode:(MTLCullMode)cull], [e setFrontFacingWinding:(MTLWinding)winding];
                 }), YES);
        }
    show("clip-distance", simple(@"clipped", @"clippedColor", MTLPixelFormatRGBA32Float, MTLPrimitiveTypeTriangle, big, 3, nil), NO);
    show("views", simple(@"plain", @"places", MTLPixelFormatRGBA32Float, MTLPrimitiveTypeTriangleStrip, cover, 4, ^(id<MTLRenderCommandEncoder> e) {
           [e setViewport:(MTLViewport){10.5, 7, 40, 30.25, 0.25, 0.75}], [e setScissorRect:(MTLScissorRect){5, 12, 40, 20}];
         }), NO);
    show("view-out", simple(@"plain", @"numbered", MTLPixelFormatR32Uint, MTLPrimitiveTypeTriangle, big, 3, ^(id<MTLRenderCommandEncoder> e) {
           [e setViewport:(MTLViewport){-20, -30, 128, 100, 0, 1}];
         }), YES);
}

/* --- lines and points --- */

static void
thin(void)
{
    puts("--- lines and points");
    struct in v[80];
    seed = 21;
    for (int i = 0; i < 80; i++)
        v[i].at = simd_make_float4(roll() * 1.8f - 0.9f, roll() * 1.8f - 0.9f, roll(), 1), v[i].color = simd_make_float4(roll(), roll(), roll(), 1);
    show("lines", simple(@"plain", @"numbered", MTLPixelFormatR32Uint, MTLPrimitiveTypeLine, v, 24, nil), YES);
    show("line-strip", simple(@"plain", @"numbered", MTLPixelFormatR32Uint, MTLPrimitiveTypeLineStrip, v + 30, 9, nil), YES);
    show("wire", simple(@"plain", @"numbered", MTLPixelFormatR32Uint, MTLPrimitiveTypeTriangle, v, 9, ^(id<MTLRenderCommandEncoder> e) { [e setTriangleFillMode:MTLTriangleFillModeLines]; }), YES);
    struct in straight[16];
    for (int i = 0; i < 8; i++) {
        float a = -0.75f + (float)i * 0.2f;
        straight[i * 2] = straight[i * 2 + 1] = v[i];
        straight[i * 2].at = i & 1 ? simd_make_float4(a, -0.5f, 0, 1) : simd_make_float4(-0.5f, a, 0, 1);
        straight[i * 2 + 1].at = i & 1 ? simd_make_float4(a, 0.5f, 0, 1) : simd_make_float4(0.5f, a, 0, 1);
    }
    show("straight-lines", simple(@"plain", @"numbered", MTLPixelFormatR32Uint, MTLPrimitiveTypeLine, straight, 16, nil), YES);
    for (int i = 0; i < 12; i++)
        v[i].at.z = (float)i * 1.25f + 0.5f;
    show("points", simple(@"points", @"pointed", MTLPixelFormatRGBA32Float, MTLPrimitiveTypePoint, v, 12, nil), NO);
}

/* --- depth and stencil --- */

static id<MTLDepthStencilState>
depth(MTLCompareFunction f, BOOL write, void (^change)(MTLDepthStencilDescriptor *))
{
    MTLDepthStencilDescriptor *d = [MTLDepthStencilDescriptor new];
    d.depthCompareFunction = f, d.depthWriteEnabled = write;
    if (change)
        change(d);
    return [dev newDepthStencilStateWithDescriptor:d];
}

static void
deep(void)
{
    puts("--- depth and stencil");
    struct in v[90];
    seed = 77;
    for (int i = 0; i < 90; i++)
        v[i].at = simd_make_float4(roll() * 2 - 1, roll() * 2 - 1, roll(), 1), v[i].color = simd_make_float4(roll(), roll(), roll(), 1);
    id<MTLBuffer> b = bytes(v, sizeof v);
    /* (and some that are cut, or kept in, at the near and far ends) */
    for (int i = 0; i < 90; i++)
        v[i].at.z = v[i].at.z * 1.5f - 0.25f;
    id<MTLBuffer> beyond = bytes(v, sizeof v);
    static const MTLPixelFormat formats[] = {MTLPixelFormatDepth32Float, MTLPixelFormatDepth16Unorm};
    for (int f = 0; f < 2; f++)
        for (int way = 0; way < 8; way++) {
            id<MTLTexture> color = target(MTLPixelFormatR32Uint, 1, 1), z = target(formats[f], 1, 1);
            NSString *function = way == 4 ? @"deep" : @"numbered";
            MTLPixelFormat pf = way == 4 ? MTLPixelFormatRGBA8Unorm : MTLPixelFormatR32Uint;
            if (way == 4)
                color = target(pf, 1, 1);
            id<MTLRenderPipelineState> p = pipeline(@"plain", way == 5 ? nil : function, pf, 1, ^(MTLRenderPipelineDescriptor *d) { d.depthAttachmentPixelFormat = formats[f]; });
            pass(color, ^(MTLRenderPassDescriptor *d) {
                  d.depthAttachment.texture = z, d.depthAttachment.loadAction = MTLLoadActionClear, d.depthAttachment.storeAction = MTLStoreActionStore, d.depthAttachment.clearDepth = way == 1 ? 0.25 : 0.8;
                }, ^(id<MTLRenderCommandEncoder> e) {
                  [e setRenderPipelineState:p];
                  [e setVertexBuffer:way == 2 || way == 3 ? beyond : b offset:0 atIndex:0];
                  [e setDepthStencilState:depth(way == 1 ? MTLCompareFunctionGreaterEqual : way == 6 ? MTLCompareFunctionNotEqual : MTLCompareFunctionLess, way != 2, nil)];
                  if (way == 3)
                      [e setDepthClipMode:MTLDepthClipModeClamp];
                  if (way == 7)
                      [e setDepthBias:1000 slopeScale:0.5f clamp:0.01f];
                  [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:90];
                });
            char name[32];
            snprintf(name, sizeof name, "depth-%d-%d", f, way);
            show(name, color, way != 3 && way != 4);
            snprintf(name, sizeof name, "depth-z-%d-%d", f, way);
            if (way != 3)
                show(name, z, NO);
        }

    for (int op = 0; op < 8; op++) {
        id<MTLTexture> color = target(MTLPixelFormatR32Uint, 1, 1), z = target(MTLPixelFormatDepth32Float_Stencil8, 1, 1), s = [z newTextureViewWithPixelFormat:MTLPixelFormatX32_Stencil8];
        id<MTLRenderPipelineState> p = pipeline(@"plain", op & 1 ? @"numbered" : nil, MTLPixelFormatR32Uint, 1, ^(MTLRenderPipelineDescriptor *d) {
            d.depthAttachmentPixelFormat = d.stencilAttachmentPixelFormat = MTLPixelFormatDepth32Float_Stencil8;
        });
        (void)s;
        id<MTLBuffer> out = [dev newBufferWithLength:SIZE * SIZE options:0];
        MTLRenderPassDescriptor *d = [MTLRenderPassDescriptor new];
        d.colorAttachments[0].texture = color, d.colorAttachments[0].loadAction = MTLLoadActionClear, d.colorAttachments[0].storeAction = MTLStoreActionStore;
        d.depthAttachment.texture = d.stencilAttachment.texture = z;
        d.depthAttachment.loadAction = d.stencilAttachment.loadAction = MTLLoadActionClear, d.depthAttachment.storeAction = d.stencilAttachment.storeAction = MTLStoreActionStore;
        d.stencilAttachment.clearStencil = 3;
        id<MTLCommandBuffer> cb = [queue commandBuffer];
        id<MTLRenderCommandEncoder> e = [cb renderCommandEncoderWithDescriptor:d];
        [e setRenderPipelineState:p], [e setVertexBuffer:b offset:0 atIndex:0], [e setStencilFrontReferenceValue:0x15 backReferenceValue:2];
        [e setDepthStencilState:depth(MTLCompareFunctionLessEqual, YES, ^(MTLDepthStencilDescriptor *ds) {
             MTLStencilDescriptor *a = [MTLStencilDescriptor new], *c = [MTLStencilDescriptor new];
             a.stencilCompareFunction = (MTLCompareFunction)((op + 5) % 8), a.stencilFailureOperation = (MTLStencilOperation)((op + 1) % 8);
             a.depthFailureOperation = (MTLStencilOperation)((op + 3) % 8), a.depthStencilPassOperation = (MTLStencilOperation)op;
             a.readMask = 0x0f, a.writeMask = 0x7e;
             c.stencilCompareFunction = MTLCompareFunctionNotEqual, c.depthStencilPassOperation = MTLStencilOperationIncrementClamp, c.stencilFailureOperation = MTLStencilOperationInvert;
             ds.frontFaceStencil = a, ds.backFaceStencil = c;
           })];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:90];
        [e endEncoding];
        id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
        [blit copyFromTexture:z sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(SIZE, SIZE, 1) toBuffer:out destinationOffset:0
            destinationBytesPerRow:SIZE destinationBytesPerImage:SIZE * SIZE options:MTLBlitOptionStencilFromDepthStencil];
        [blit endEncoding];
        [cb commit], [cb waitUntilCompleted];
        printf("stencil-%d: %08x %08x\n", op, sum(out.contents, SIZE * SIZE), ({ uint32_t q[SIZE * SIZE]; [color getBytes:q bytesPerRow:SIZE * 4 fromRegion:MTLRegionMake2D(0, 0, SIZE, SIZE) mipmapLevel:0]; sum(q, sizeof q); }));
    }

    /* How many samples passed. */
    id<MTLTexture> color = target(MTLPixelFormatR32Uint, 1, 1), z = target(MTLPixelFormatDepth32Float, 1, 1);
    id<MTLBuffer> counts = [dev newBufferWithLength:64 options:0];
    memset(counts.contents, 0xff, 64);
    id<MTLRenderPipelineState> p = pipeline(@"plain", @"numbered", MTLPixelFormatR32Uint, 1, ^(MTLRenderPipelineDescriptor *d) { d.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float; });
    pass(color, ^(MTLRenderPassDescriptor *d) {
          d.depthAttachment.texture = z, d.depthAttachment.loadAction = MTLLoadActionClear, d.visibilityResultBuffer = counts;
        }, ^(id<MTLRenderCommandEncoder> e) {
          [e setRenderPipelineState:p], [e setVertexBuffer:b offset:0 atIndex:0], [e setDepthStencilState:depth(MTLCompareFunctionLess, YES, nil)];
          for (NSUInteger i = 0; i < 4; i++) {
              [e setVisibilityResultMode:i == 3 ? MTLVisibilityResultModeBoolean : MTLVisibilityResultModeCounting offset:i * 8];
              [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:i * 6 vertexCount:6];
          }
          [e setVisibilityResultMode:MTLVisibilityResultModeDisabled offset:0];
          [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:90];
        });
    const uint64_t *n = counts.contents;
    printf("visible %llu %llu %llu %d %llx\n", n[0], n[1], n[2], n[3] != 0, n[4]);
}

/* --- what comes out --- */

static void
colors(void)
{
    puts("--- colors");
    id<MTLBuffer> b = bytes(cover, sizeof cover);
    static const MTLPixelFormat formats[] = {MTLPixelFormatRGBA8Unorm, MTLPixelFormatBGRA8Unorm_sRGB, MTLPixelFormatRGBA16Float, MTLPixelFormatRGB10A2Unorm, MTLPixelFormatRGBA8Snorm, MTLPixelFormatRG11B10Float, MTLPixelFormatRGBA32Float};
    for (size_t f = 0; f < sizeof formats / sizeof *formats; f++) {
        id<MTLTexture> t = target(formats[f], 1, 1);
        id<MTLRenderPipelineState> p = pipeline(@"plain", @"colored", formats[f], 1, nil);
        pass(t, nil, ^(id<MTLRenderCommandEncoder> e) {
          [e setRenderPipelineState:p], [e setVertexBuffer:b offset:0 atIndex:0];
          [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
        });
        char name[32];
        snprintf(name, sizeof name, "format-%lu", (unsigned long)formats[f]);
        show(name, t, NO);
    }
    /* Every factor and operation, over a constant color. */
    for (int i = 0; i < 24; i++) {
        MTLPixelFormat format = i % 3 == 2 ? MTLPixelFormatRGBA32Float : i % 3 ? MTLPixelFormatRGBA16Float : MTLPixelFormatRGBA8Unorm;
        id<MTLTexture> t = target(format, 1, 1);
        BOOL two = i >= 15 && i < 19;
        id<MTLRenderPipelineState> p = pipeline(@"plain", two ? @"dual" : @"colored", format, 1, ^(MTLRenderPipelineDescriptor *d) {
            MTLRenderPipelineColorAttachmentDescriptor *c = d.colorAttachments[0];
            c.blendingEnabled = YES;
            c.sourceRGBBlendFactor = (MTLBlendFactor)(i < 19 ? i : 4), c.destinationRGBBlendFactor = (MTLBlendFactor)(i < 19 && !two ? (i + 5) % 15 : 5);
            c.sourceAlphaBlendFactor = (MTLBlendFactor)((i + 3) % 15), c.destinationAlphaBlendFactor = (MTLBlendFactor)((i + 9) % 15);
            c.rgbBlendOperation = (MTLBlendOperation)(i < 19 ? 0 : i - 19), c.alphaBlendOperation = (MTLBlendOperation)(i % 5);
            if (i == 7)
                c.writeMask = MTLColorWriteMaskRed | MTLColorWriteMaskBlue;
        });
        pass(t, nil, ^(id<MTLRenderCommandEncoder> e) {
          [e setRenderPipelineState:p], [e setVertexBuffer:b offset:0 atIndex:0], [e setBlendColorRed:0.5f green:0.125f blue:1.5f alpha:0.75f];
          [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
        });
        char name[32];
        snprintf(name, sizeof name, "blend-%d", i);
        show(name, t, NO);
    }
    id<MTLTexture> t[3] = {target(MTLPixelFormatRGBA32Float, 1, 1), target(MTLPixelFormatRGBA16Uint, 1, 1), target(MTLPixelFormatRG16Snorm, 1, 1)};
    id<MTLTexture> __strong *all = t;
    id<MTLRenderPipelineState> p = pipeline(@"plain", @"several", MTLPixelFormatRGBA32Float, 1, ^(MTLRenderPipelineDescriptor *d) {
        d.colorAttachments[1].pixelFormat = MTLPixelFormatRGBA16Uint, d.colorAttachments[2].pixelFormat = MTLPixelFormatRG16Snorm;
    });
    pass(t[0], ^(MTLRenderPassDescriptor *d) {
          for (NSUInteger i = 1; i < 3; i++)
              d.colorAttachments[i].texture = all[i], d.colorAttachments[i].loadAction = MTLLoadActionClear, d.colorAttachments[i].clearColor = MTLClearColorMake(7, -3, 0.5, 100000);
        }, ^(id<MTLRenderCommandEncoder> e) {
          [e setRenderPipelineState:p], [e setVertexBytes:big length:sizeof big atIndex:0];
          [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        });
    show("several-0", t[0], NO), show("several-1", t[1], YES);
    int16_t two[SIZE * SIZE * 2];
    [t[2] getBytes:two bytesPerRow:SIZE * 4 fromRegion:MTLRegionMake2D(0, 0, SIZE, SIZE) mipmapLevel:0];
    for (int i = 0; i < 8; i++)
        printf("%.3f ", (float)two[i * 977 + 40] / 32767);
    puts("");
    static const char *const names[] = {"reading", "holes"};
    for (int i = 0; i < 2; i++) {
        id<MTLTexture> r = target(MTLPixelFormatRGBA32Float, 1, 1);
        id<MTLRenderPipelineState> q = pipeline(@"plain", @(names[i]), MTLPixelFormatRGBA32Float, 1, nil);
        pass(r, nil, ^(id<MTLRenderCommandEncoder> e) {
          [e setRenderPipelineState:q], [e setVertexBuffer:b offset:0 atIndex:0];
          for (int k = 0; k < 3; k++)
              [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
        });
        show(names[i], r, NO);
    }
}

/* --- samples --- */

static void
samples(void)
{
    puts("--- samples");
    struct in v[60];
    seed = 5;
    for (int i = 0; i < 60; i++)
        v[i].at = simd_make_float4(roll() * 2 - 1, roll() * 2 - 1, roll(), 1), v[i].color = simd_make_float4(roll(), roll(), roll(), 1);
    id<MTLBuffer> b = bytes(v, sizeof v);
    static const char *const functions[] = {"numbered", "colored", "masked", "sampled", "centroid", "colored", "numbered"};
    for (NSUInteger n = 2; n <= 4; n += 2)
        for (int k = 0; k < 7; k++) {
            MTLPixelFormat format = strcmp(functions[k], "numbered") ? MTLPixelFormatRGBA32Float : MTLPixelFormatRGBA8Unorm;
            NSString *f = k == 0 || k == 6 ? @"places" : @(functions[k]);
            if (k == 0 || k == 6)
                format = MTLPixelFormatRGBA32Float;
            id<MTLTexture> many = target(format, n, 1), one = target(format, 1, 1);
            id<MTLRenderPipelineState> p = pipeline(@"plain", f, format, n, ^(MTLRenderPipelineDescriptor *d) { d.alphaToCoverageEnabled = k == 5; });
            pass(many, ^(MTLRenderPassDescriptor *d) { d.colorAttachments[0].resolveTexture = one, d.colorAttachments[0].storeAction = MTLStoreActionMultisampleResolve; },
                 ^(id<MTLRenderCommandEncoder> e) {
                   [e setRenderPipelineState:p], [e setVertexBuffer:b offset:0 atIndex:0];
                   [e drawPrimitives:k == 6 ? MTLPrimitiveTypeLine : MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:k == 0 ? 60 : 12];
                 });
            char name[40];
            snprintf(name, sizeof name, "samples-%lu-%d", n, k);
            show(name, one, NO);
        }
}

/* Sides only, with samples; depth and stencil from several samples; and one level, slice or plane of a texture. */
static void
parts(void)
{
    puts("--- parts");
    struct in v[30];
    seed = 15;
    for (int i = 0; i < 30; i++)
        v[i].at = simd_make_float4(roll() * 2 - 1, roll() * 2 - 1, roll(), 1), v[i].color = simd_make_float4(roll(), roll(), roll(), 1);
    id<MTLBuffer> b = bytes(v, sizeof v);
    id<MTLTexture> many = target(MTLPixelFormatRGBA32Float, 4, 1), one = target(MTLPixelFormatRGBA32Float, 1, 1);
    id<MTLRenderPipelineState> p = pipeline(@"plain", @"white", MTLPixelFormatRGBA32Float, 4, nil);
    pass(many, ^(MTLRenderPassDescriptor *d) { d.colorAttachments[0].resolveTexture = one, d.colorAttachments[0].storeAction = MTLStoreActionMultisampleResolve; }, ^(id<MTLRenderCommandEncoder> e) {
      [e setRenderPipelineState:p], [e setVertexBuffer:b offset:0 atIndex:0], [e setTriangleFillMode:MTLTriangleFillModeLines];
      [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:12];
    });
    show("wire-samples", one, NO);
    for (int k = 0; k < 3; k++) {
        id<MTLTexture> z = target(MTLPixelFormatDepth32Float, 4, 1), to = target(MTLPixelFormatDepth32Float, 1, 1);
        id<MTLRenderPipelineState> q = pipeline(@"plain", nil, MTLPixelFormatInvalid, 4, ^(MTLRenderPipelineDescriptor *d) { d.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float; });
        pass(nil, ^(MTLRenderPassDescriptor *d) {
              d.depthAttachment.texture = z, d.depthAttachment.resolveTexture = to, d.depthAttachment.loadAction = MTLLoadActionClear, d.depthAttachment.storeAction = MTLStoreActionMultisampleResolve;
              d.depthAttachment.depthResolveFilter = (MTLMultisampleDepthResolveFilter)k;
            }, ^(id<MTLRenderCommandEncoder> e) {
              [e setRenderPipelineState:q], [e setVertexBuffer:b offset:0 atIndex:0], [e setDepthStencilState:depth(MTLCompareFunctionLess, YES, nil)];
              [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:30];
            });
        char name[32];
        snprintf(name, sizeof name, "depth-resolve-%d", k);
        show(name, to, NO);
    }
    MTLTextureDescriptor *d = [MTLTextureDescriptor new];
    d.textureType = MTLTextureType3D, d.pixelFormat = MTLPixelFormatR32Uint, d.width = d.height = 32, d.depth = 4, d.mipmapLevelCount = 2, d.usage = MTLTextureUsageRenderTarget, d.storageMode = MTLStorageModeShared;
    id<MTLTexture> deep = [dev newTextureWithDescriptor:d];
    d.textureType = MTLTextureTypeCubeArray, d.depth = 1, d.arrayLength = 2;
    id<MTLTexture> cube = [dev newTextureWithDescriptor:d];
    id<MTLRenderPipelineState> n = pipeline(@"plain", @"numbered", MTLPixelFormatR32Uint, 1, nil);
    for (int k = 0; k < 4; k++) {
        id<MTLTexture> t = k & 1 ? cube : deep;
        NSUInteger level = k > 1, size = 32u >> level;
        pass(t, ^(MTLRenderPassDescriptor *r) {
              r.colorAttachments[0].clearColor = MTLClearColorMake(k + 1, 0, 0, 0), r.colorAttachments[0].level = level;
              if (k & 1) r.colorAttachments[0].slice = 7; else r.colorAttachments[0].depthPlane = 1;
            }, ^(id<MTLRenderCommandEncoder> e) {
              [e setRenderPipelineState:n], [e setVertexBuffer:b offset:0 atIndex:0], [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            });
        uint32_t out[32 * 32];
        [t getBytes:out bytesPerRow:size * 4 bytesPerImage:size * size * 4 fromRegion:MTLRegionMake3D(0, 0, k & 1 ? 0 : 1, size, size, 1) mipmapLevel:level slice:k & 1 ? 7 : 0];
        printf("part %d: %08x %x\n", k, sum(out, size * size * 4), out[0]);
    }
}

/* --- vertices --- */

static void
vertices(void)
{
    puts("--- vertices");
    uint8_t data[1024];
    seed = 1;
    for (size_t i = 0; i < sizeof data; i++)
        data[i] = (uint8_t)(roll() * 256);
    /* (no floats that aren't numbers) */
    id<MTLBuffer> b = bytes(data, sizeof data);
    static const int formats[][6] = {
        {MTLVertexFormatUChar4Normalized, MTLVertexFormatShort2Normalized, MTLVertexFormatChar3, MTLVertexFormatUShort2, MTLVertexFormatUInt1010102Normalized, MTLVertexFormatUCharNormalized},
        {MTLVertexFormatInt1010102Normalized, MTLVertexFormatUShort4Normalized, MTLVertexFormatShort4, MTLVertexFormatUChar2, MTLVertexFormatChar4Normalized, MTLVertexFormatShortNormalized},
        {MTLVertexFormatUChar4Normalized_BGRA, MTLVertexFormatChar2Normalized, MTLVertexFormatInt3, MTLVertexFormatUInt, MTLVertexFormatUShort3Normalized, MTLVertexFormatCharNormalized},
        {MTLVertexFormatUChar3Normalized, MTLVertexFormatShort4Normalized, MTLVertexFormatShort, MTLVertexFormatUChar, MTLVertexFormatUChar2Normalized, MTLVertexFormatUShortNormalized}};
    for (int k = 0; k < 4; k++) {
        MTLVertexDescriptor *v = [MTLVertexDescriptor new];
        for (NSUInteger i = 0; i < 6; i++)
            v.attributes[i].format = (MTLVertexFormat)formats[k][i], v.attributes[i].offset = i * 12, v.attributes[i].bufferIndex = i < 3 ? 0 : i < 5 ? 1 : 2;
        v.layouts[0].stride = 40, v.layouts[1].stride = 72, v.layouts[1].stepFunction = MTLVertexStepFunctionPerInstance, v.layouts[1].stepRate = (NSUInteger)k % 3 + 1;
        v.layouts[2].stride = 64, v.layouts[2].stepFunction = MTLVertexStepFunctionConstant, v.layouts[2].stepRate = 0;
        id<MTLRenderPipelineState> p = pipeline(@"fetch", nil, MTLPixelFormatRGBA8Unorm, 1, ^(MTLRenderPipelineDescriptor *d) { d.rasterizationEnabled = NO, d.vertexDescriptor = v; });
        id<MTLBuffer> out = [dev newBufferWithLength:80 * 40 options:0], count = [dev newBufferWithLength:4 options:0];
        uint16_t index[] = {0, 2, 1, 5, 4, 3, 7, 6};
        id<MTLBuffer> indices = bytes(index, sizeof index);
        pass(target(MTLPixelFormatRGBA8Unorm, 1, 1), nil, ^(id<MTLRenderCommandEncoder> e) {
          [e setRenderPipelineState:p], [e setVertexBuffer:out offset:0 atIndex:10], [e setVertexBuffer:count offset:0 atIndex:11];
          for (NSUInteger i = 0; i < 3; i++)
              [e setVertexBuffer:b offset:i * 4 atIndex:i];
          if (k & 1)
              [e drawIndexedPrimitives:MTLPrimitiveTypePoint indexCount:8 indexType:MTLIndexTypeUInt16 indexBuffer:indices indexBufferOffset:0 instanceCount:4 baseVertex:3 baseInstance:2];
          else
              [e drawPrimitives:MTLPrimitiveTypePoint vertexStart:2 vertexCount:8 instanceCount:4 baseInstance:1];
        });
        printf("ran %u\n", *(uint32_t *)count.contents);
        for (int i = 0; i < 32; i += 5) {
            const uint8_t *o = (uint8_t *)out.contents + i * 96;
            float f[8], last;
            int32_t c[6];
            __fp16 h[3];
            uint32_t ids[4];
            memcpy(f, o, 32), memcpy(c, o + 32, 24), memcpy(h, o + 56, 6), memcpy(&last, o + 64, 4), memcpy(ids, o + 68, 16);
            printf("fetch %d %d: %.4f %.4f %.4f %.4f, %.4f %.4f %.4f %.4f, %d %d %d %d, %d %d, %.3f %.3f %.3f, %.4f, %u %u %u %u\n", k, i, f[0], f[1], f[2], f[3], f[4], f[5], f[6], f[7], c[0], c[1], c[2], c[3], c[4],
                   c[5], (float)h[0], (float)h[1], (float)h[2], last, ids[0], ids[1], ids[2], ids[3]);
        }
    }

    /* Instances, indices, restarts, and draws that a buffer says. */
    struct in v[40];
    seed = 31;
    for (int i = 0; i < 40; i++)
        v[i].at = simd_make_float4(roll() * 2 - 1, roll() * 2 - 1, roll(), 1), v[i].color = simd_make_float4(roll(), roll(), roll(), 1);
    id<MTLBuffer> vb = bytes(v, sizeof v);
    uint16_t strip[] = {0, 1, 2, 3, 0xffff, 4, 5, 6, 0xffff, 0xffff, 7, 8, 9, 10, 11, 0xffff, 12, 13};
    uint32_t list[] = {3, 1, 2, 9, 8, 7, 20, 30, 10, 11, 5, 2, 9};
    MTLDrawPrimitivesIndirectArguments one = {6, 2, 3, 1};
    MTLDrawIndexedPrimitivesIndirectArguments two = {9, 1, 3, 4, 5};
    id<MTLBuffer> sb = bytes(strip, sizeof strip), lb = bytes(list, sizeof list), ob = bytes(&one, sizeof one), tb = bytes(&two, sizeof two);
    id<MTLRenderPipelineState> p = pipeline(@"plain", @"numbered", MTLPixelFormatR32Uint, 1, nil);
    for (int k = 0; k < 6; k++) {
        id<MTLTexture> t = target(MTLPixelFormatR32Uint, 1, 1);
        pass(t, nil, ^(id<MTLRenderCommandEncoder> e) {
          [e setRenderPipelineState:p], [e setVertexBuffer:vb offset:0 atIndex:0];
          switch (k) {
          case 0: [e drawIndexedPrimitives:MTLPrimitiveTypeTriangleStrip indexCount:18 indexType:MTLIndexTypeUInt16 indexBuffer:sb indexBufferOffset:0]; break;
          case 1: [e drawIndexedPrimitives:MTLPrimitiveTypeLineStrip indexCount:16 indexType:MTLIndexTypeUInt16 indexBuffer:sb indexBufferOffset:4 instanceCount:2]; break;
          case 2: [e drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:12 indexType:MTLIndexTypeUInt32 indexBuffer:lb indexBufferOffset:4 instanceCount:2 baseVertex:-1 baseInstance:3]; break;
          case 3: [e drawPrimitives:MTLPrimitiveTypeTriangle indirectBuffer:ob indirectBufferOffset:0]; break;
          case 4: [e drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexType:MTLIndexTypeUInt32 indexBuffer:lb indexBufferOffset:0 indirectBuffer:tb indirectBufferOffset:0]; break;
          default: [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:5 vertexCount:11 instanceCount:2]; break;
          }
        });
        char name[32];
        snprintf(name, sizeof name, "drawn-%d", k);
        show(name, t, YES);
    }
}

/* --- layers, views, textures, passes --- */

static void
others(void)
{
    puts("--- others");
    id<MTLTexture> layers = target(MTLPixelFormatRGBA32Float, 1, 3);
    id<MTLRenderPipelineState> p = pipeline(@"layered", @"layerColor", MTLPixelFormatRGBA32Float, 1, ^(MTLRenderPipelineDescriptor *d) { d.inputPrimitiveTopology = MTLPrimitiveTopologyClassTriangle; });
    pass(layers, ^(MTLRenderPassDescriptor *d) { d.renderTargetArrayLength = 3; }, ^(id<MTLRenderCommandEncoder> e) {
      MTLViewport v[2] = {{0, 0, 40, 40, 0, 1}, {20, 24, 44, 30, 0, 1}};
      MTLScissorRect s[2] = {{0, 0, 64, 64}, {30, 0, 20, 64}};
      [e setRenderPipelineState:p], [e setVertexBytes:big length:sizeof big atIndex:0], [e setViewports:v count:2], [e setScissorRects:s count:2];
      [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3 instanceCount:6];
    });
    show("layers", layers, NO);

    /* A texture in perspective, with its levels made here. */
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA32Float width:32 height:32 mipmapped:YES];
    td.storageMode = MTLStorageModeShared;
    id<MTLTexture> t = [dev newTextureWithDescriptor:td];
    for (NSUInteger l = 0; l < t.mipmapLevelCount; l++) {
        NSUInteger n = 32u >> l;
        simd_float4 *q = malloc(n * n * 16);
        for (NSUInteger i = 0; i < n * n; i++)
            q[i] = simd_make_float4((float)l / 8, (float)(i % n) / (float)n, (float)(i / n) / (float)n, 1);
        [t replaceRegion:MTLRegionMake2D(0, 0, n, n) mipmapLevel:l withBytes:q bytesPerRow:n * 16];
        free(q);
    }
    static const struct in floor[4] = {{{-1, -1, 0, 1}, {0, 0, 0, 1}}, {{1, -1, 0, 1}, {3, 0, 1, 1}}, {{-3, 3, 3, 4}, {0, 8, 0, 0}}, {{3, 3, 3, 4}, {3, 8, 1, 0}}};
    for (int k = 0; k < 4; k++) {
        MTLSamplerDescriptor *s = [MTLSamplerDescriptor new];
        s.sAddressMode = s.tAddressMode = MTLSamplerAddressModeRepeat;
        s.minFilter = s.magFilter = MTLSamplerMinMagFilterLinear, s.mipFilter = k & 1 ? MTLSamplerMipFilterLinear : MTLSamplerMipFilterNearest;
        id<MTLSamplerState> state = [dev newSamplerStateWithDescriptor:s];
        char name[32];
        snprintf(name, sizeof name, "textured-%d", k);
        show(name, simple(@"textured", k < 2 ? @"texel" : @"levels", MTLPixelFormatRGBA32Float, MTLPrimitiveTypeTriangleStrip, floor, 4, ^(id<MTLRenderCommandEncoder> e) {
               [e setFragmentTexture:t atIndex:0], [e setFragmentSamplerState:state atIndex:0];
             }), NO);
    }

    /* Several encoders in one pass; what was there kept; a described vertex. */
    id<MTLTexture> r = target(MTLPixelFormatRGBA8Unorm, 1, 1);
    id<MTLRenderPipelineState> q = pipeline(@"plain", @"colored", MTLPixelFormatRGBA8Unorm, 1, nil);
    for (int k = 0; k < 2; k++) {
        MTLRenderPassDescriptor *d = [MTLRenderPassDescriptor new];
        d.colorAttachments[0].texture = r, d.colorAttachments[0].loadAction = k ? MTLLoadActionLoad : MTLLoadActionClear, d.colorAttachments[0].storeAction = MTLStoreActionStore;
        id<MTLCommandBuffer> b = [queue commandBuffer];
        id<MTLParallelRenderCommandEncoder> all = [b parallelRenderCommandEncoderWithDescriptor:d];
        id<MTLRenderCommandEncoder> first = [all renderCommandEncoder], second = [all renderCommandEncoder];
        struct in v[2][3];
        for (int i = 0; i < 6; i++)
            v[i / 3][i % 3] = big[i % 3], v[i / 3][i % 3].color = simd_make_float4(i > 2, k, 0, 1), v[i / 3][i % 3].at.x += i > 2 ? 0.25f : (float)k * -0.5f;
        [second setRenderPipelineState:q], [second setVertexBytes:v[1] length:sizeof v[1] atIndex:0], [second drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3], [second endEncoding];
        [first setRenderPipelineState:q], [first setVertexBytes:v[0] length:sizeof v[0] atIndex:0], [first drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3], [first endEncoding];
        [all endEncoding], [b commit], [b waitUntilCompleted];
    }
    show("parallel", r, YES);
}

static void
wrong(void)
{
    puts("--- wrong and reflected");
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    NSError *error = nil;
    d.vertexFunction = [library newFunctionWithName:@"plain"], d.fragmentFunction = [library newFunctionWithName:@"unmatched"], d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
    printf("%d", [dev newRenderPipelineStateWithDescriptor:d error:&error] == nil), printf(" %d\n", error != nil);
    d.vertexFunction = [library newFunctionWithName:@"textured"], d.fragmentFunction = [library newFunctionWithName:@"texel"], d.label = @"with a name";
    MTLAutoreleasedRenderPipelineReflection r = nil;
    id<MTLRenderPipelineState> p = [dev newRenderPipelineStateWithDescriptor:d options:MTLPipelineOptionBindingInfo | MTLPipelineOptionBufferTypeInfo reflection:&r error:&error];
    printf("%s: %lu %lu\n", p.label.UTF8String, r.vertexBindings.count, r.fragmentBindings.count);
    for (id<MTLBinding> b in [r.vertexBindings arrayByAddingObjectsFromArray:r.fragmentBindings])
        printf("%s: %ld at %lu, access %lu, used %d\n", b.name.UTF8String, (long)b.type, b.index, (unsigned long)b.access, b.isUsed);
    for (MTLVertexAttribute *a in [library newFunctionWithName:@"described"].vertexAttributes)
        printf("%s: %lu at %lu, active %d\n", a.name.UTF8String, (unsigned long)a.attributeType, a.attributeIndex, a.active);
}

int
main(int argc, char **argv)
{
    @autoreleasepool {
        setenv("FINCH_METAL_SOFTWARE", "1", 1);
        setvbuf(stdout, NULL, _IOLBF, 0);
        BOOL source = argc > 1 && !strcmp(argv[1], "source");    /* the shaders compiled here and now */
        folder = argc > 1 && !source ? argv[1] : NULL;
        dev = MTLCreateSystemDefaultDevice();
        Dl_info info = {0};
        dladdr((const void *)MTLCreateSystemDefaultDevice, &info);
        printf("%s in %s\n", dev.name.UTF8String, info.dli_fname);
        if (!dev)
            return 1;
        queue = [dev newCommandQueue];
        unsigned long size = 0;
        const uint8_t *data = getsectiondata(&_mh_execute_header, "__DATA", source ? "__source" : "__metallib", &size);
        NSError *error = nil;
        library = source ? [dev newLibraryWithSource:[[NSString alloc] initWithBytes:data length:size encoding:NSUTF8StringEncoding] options:nil error:&error]
                         : [dev newLibraryWithData:dispatch_data_create(data, size, NULL, NULL) error:&error];
        if (!library) {
            printf("no library: %s\n", error.localizedDescription.UTF8String);
            return 1;
        }
        shapes(), thin(), deep(), colors(), samples(), parts(), vertices(), others(), wrong();
    }
    return 0;
}
