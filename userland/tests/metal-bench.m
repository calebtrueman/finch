/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * How long the software device takes for ordinary frames: no test, nothing compares it. Time on the clock and on all CPUs, a frame, in ms (the median of
 * the frames), and instructions, which other work going on changes least. finch-metal-bench [SCENE [FRAMES]]
 *
 * ui     1600x1000: a background picture, 12 cards with shadow and round corners, 400 glyphs from an atlas, and a bar that blurs what's behind it (a
 *        quarter of the size, a Gaussian across and down)
 * scene  800x600: 4,000 triangles (a bumpy ball and a floor) with depth, a texture with mipmaps, a light at each pixel, four samples
 * scene1 the same with one sample
 * draws  800x600: 100 cubes of about 60 pixels, each a draw with its own matrix, with depth; draws4 the same with four samples; tiny the same of 6 pixels
 * image  1600x1000: kernels like a chain of image filters: exposure and a color matrix, a Gaussian across and down, a blend by a mask, to 8 bits
 * mps    1600x1000: MetalPerformanceShaders' Gaussian, sigma 6
 */
#import "metal-device.h"
#import <Foundation/Foundation.h>
#import <MetalPerformanceShaders/MetalPerformanceShaders.h>
#include <libproc.h>
#include <math.h>
#include <sys/resource.h>

static id<MTLDevice> dev;
static id<MTLCommandQueue> queue;
static id<MTLLibrary> library;

static NSString *const kSource = @"#include <metal_stdlib>\n"
"using namespace metal;\n"
"struct Rect { float4 frame; float4 uv; float4 color; float radius, soft; };\n"
"struct Out { float4 position [[position]]; float2 uv, local; float2 half_size [[flat]]; float4 color [[flat]]; float2 shape [[flat]]; };\n"
"vertex Out rect_vertex(uint v [[vertex_id]], uint i [[instance_id]], const device Rect *r [[buffer(0)]], constant float2 &size [[buffer(1)]]) {\n"
"  Rect q = r[i]; float2 c = float2(v & 1, v >> 1); float2 grow = q.soft; Out o; float2 half_size = q.frame.zw / 2;\n"
"  float2 p = q.frame.xy - grow + c * (q.frame.zw + 2 * grow);\n"
"  o.position = float4(p / size * float2(2, -2) + float2(-1, 1), 0, 1); o.uv = mix(q.uv.xy, q.uv.zw, c); o.local = p - q.frame.xy - half_size;\n"
"  o.half_size = half_size; o.color = q.color; o.shape = float2(q.radius, q.soft); return o; }\n"
"static float outside(float2 p, float2 b, float r) { float2 q = abs(p) - b + r; return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r; }\n"
"fragment float4 round_fragment(Out in [[stage_in]]) { float d = outside(in.local, in.half_size, in.shape.x); float s = max(in.shape.y, 0.5);\n"
"  float a = 1 - smoothstep(-s, s, d); return float4(in.color.rgb * in.color.a, in.color.a) * a; }\n"
"fragment float4 picture_fragment(Out in [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]]) { return t.sample(s, in.uv); }\n"
"fragment float4 glyph_fragment(Out in [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]]) {\n"
"  float a = t.sample(s, in.uv).r * in.color.a; return float4(in.color.rgb * a, a); }\n"
"fragment float4 blur_fragment(Out in [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]], constant float2 &by [[buffer(0)]]) {\n"
"  float4 sum = t.sample(s, in.uv) * 0.1964825501511404;\n"
"  sum += (t.sample(s, in.uv + by * 1.411764705882353) + t.sample(s, in.uv - by * 1.411764705882353)) * 0.2969069646728344;\n"
"  sum += (t.sample(s, in.uv + by * 3.2941176470588234) + t.sample(s, in.uv - by * 3.2941176470588234)) * 0.09447039785044732;\n"
"  sum += (t.sample(s, in.uv + by * 5.176470588235294) + t.sample(s, in.uv - by * 5.176470588235294)) * 0.010381362401148057; return sum; }\n"
"struct Vertex { packed_float3 position; packed_float3 normal; packed_float2 uv; };\n"
"struct Frame { float4x4 matrix; float4 light, eye; };\n"
"struct Lit { float4 position [[position]]; float3 at, normal; float2 uv; };\n"
"vertex Lit lit_vertex(uint i [[vertex_id]], const device Vertex *v [[buffer(0)]], constant Frame &f [[buffer(1)]]) {\n"
"  Lit o; o.at = v[i].position; o.normal = v[i].normal; o.uv = v[i].uv; o.position = f.matrix * float4(o.at, 1); return o; }\n"
"fragment float4 lit_fragment(Lit in [[stage_in]], constant Frame &f [[buffer(1)]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]]) {\n"
"  float3 n = normalize(in.normal), l = normalize(f.light.xyz - in.at), e = normalize(f.eye.xyz - in.at), h = normalize(l + e);\n"
"  float3 c = t.sample(s, in.uv).rgb * (0.15 + 0.85 * saturate(dot(n, l))) + 0.4 * pow(saturate(dot(n, h)), 32.0); return float4(c, 1); }\n"
"kernel void color(texture2d<float, access::read> in [[texture(0)]], texture2d<float, access::write> out [[texture(1)]], constant float4x4 &m [[buffer(0)]],\n"
"  uint2 p [[thread_position_in_grid]]) { float4 c = in.read(p); c.rgb /= max(c.a, 1e-4); c.rgb *= exp2(0.3); c = saturate(m * c); c.rgb *= c.a; out.write(c, p); }\n"
"kernel void gauss(texture2d<float, access::sample> in [[texture(0)]], texture2d<float, access::write> out [[texture(1)]], constant float *w [[buffer(0)]],\n"
"  constant int2 &by [[buffer(1)]], uint2 p [[thread_position_in_grid]]) { constexpr sampler s(coord::pixel, address::clamp_to_edge, filter::nearest);\n"
"  float4 c = 0; for (int i = -8; i <= 8; i++) c += w[abs(i)] * in.sample(s, float2(int2(p) + by * i) + 0.5); out.write(c, p); }\n"
"kernel void blend(texture2d<float, access::read> a [[texture(0)]], texture2d<float, access::read> b [[texture(1)]], texture2d<float, access::read> mask [[texture(2)]],\n"
"  texture2d<float, access::write> out [[texture(3)]], uint2 p [[thread_position_in_grid]]) { out.write(mix(a.read(p), b.read(p), mask.read(p).r), p); }\n";

static id<MTLTexture>
texture(MTLPixelFormat format, NSUInteger w, NSUInteger h, NSUInteger samples, BOOL mips, void (^fill)(uint8_t *, NSUInteger, NSUInteger))
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:w height:h mipmapped:mips];
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite | MTLTextureUsageRenderTarget;
    if (samples > 1)
        d.textureType = MTLTextureType2DMultisample, d.sampleCount = samples, d.usage = MTLTextureUsageRenderTarget, d.storageMode = MTLStorageModePrivate;
    id<MTLTexture> t = [dev newTextureWithDescriptor:d];
    if (fill) {
        NSUInteger n = format == MTLPixelFormatR8Unorm ? 1 : 4;
        uint8_t *all = malloc(w * h * n);
        for (NSUInteger y = 0; y < h; y++)
            for (NSUInteger x = 0; x < w; x++)
                fill(all + (y * w + x) * n, x, y);
        [t replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:all bytesPerRow:w * n];
        free(all);
        if (mips) {
            id<MTLCommandBuffer> b = [queue commandBuffer];
            id<MTLBlitCommandEncoder> e = [b blitCommandEncoder];
            [e generateMipmapsForTexture:t], [e endEncoding], [b commit];
        }
    }
    return t;
}
static id<MTLRenderPipelineState>
pipeline(NSString *vertex, NSString *fragment, BOOL blends, NSUInteger samples, BOOL depth)
{
    MTLRenderPipelineDescriptor *d = [[MTLRenderPipelineDescriptor alloc] init];
    d.vertexFunction = [library newFunctionWithName:vertex], d.fragmentFunction = [library newFunctionWithName:fragment];
    d.rasterSampleCount = samples;
    MTLRenderPipelineColorAttachmentDescriptor *c = d.colorAttachments[0];
    c.pixelFormat = MTLPixelFormatBGRA8Unorm, c.blendingEnabled = blends;
    c.sourceRGBBlendFactor = c.sourceAlphaBlendFactor = MTLBlendFactorOne;
    c.destinationRGBBlendFactor = c.destinationAlphaBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
    if (depth)
        d.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
    NSError *e = nil;
    id<MTLRenderPipelineState> p = [dev newRenderPipelineStateWithDescriptor:d error:&e];
    if (!p)
        printf("%s\n", e.localizedDescription.UTF8String), exit(1);
    return p;
}
static MTLRenderPassDescriptor *
pass(id<MTLTexture> to, MTLLoadAction load)
{
    MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
    p.colorAttachments[0].texture = to, p.colorAttachments[0].loadAction = load, p.colorAttachments[0].storeAction = MTLStoreActionStore;
    p.colorAttachments[0].clearColor = MTLClearColorMake(0.2, 0.3, 0.4, 1);
    return p;
}

typedef struct { float frame[4], uv[4], color[4], radius, soft, pad[2]; } Rect4;
static void (^ui(void))(id<MTLCommandBuffer>)
{
    const float W = 1600, H = 1000;
    id<MTLTexture> to = texture(MTLPixelFormatBGRA8Unorm, 1600, 1000, 1, NO, nil);
    id<MTLTexture> back = texture(MTLPixelFormatBGRA8Unorm, 1600, 1000, 1, NO, ^(uint8_t *p, NSUInteger x, NSUInteger y) { p[0] = x / 7, p[1] = y / 4, p[2] = (x ^ y) & 0x7f, p[3] = 255; });
    id<MTLTexture> atlas = texture(MTLPixelFormatR8Unorm, 512, 512, 1, NO, ^(uint8_t *p, NSUInteger x, NSUInteger y) { *p = ((x / 3 ^ y / 5) & 3) == 1 ? 255 : (x * y) & 63; });
    id<MTLTexture> small0 = texture(MTLPixelFormatBGRA8Unorm, 400, 30, 1, NO, nil), small1 = texture(MTLPixelFormatBGRA8Unorm, 400, 30, 1, NO, nil);
    id<MTLRenderPipelineState> picture = pipeline(@"rect_vertex", @"picture_fragment", NO, 1, NO), rounded = pipeline(@"rect_vertex", @"round_fragment", YES, 1, NO),
                               glyphs = pipeline(@"rect_vertex", @"glyph_fragment", YES, 1, NO), blur = pipeline(@"rect_vertex", @"blur_fragment", NO, 1, NO);
    MTLSamplerDescriptor *sd = [[MTLSamplerDescriptor alloc] init];
    sd.minFilter = sd.magFilter = MTLSamplerMinMagFilterLinear;
    id<MTLSamplerState> sampler = [dev newSamplerStateWithDescriptor:sd];
    NSMutableData *cards = [NSMutableData data], *text = [NSMutableData data];
    for (int i = 0; i < 12; i++) {
        float x = 40 + (i % 4) * 390, y = 160 + (i / 4) * 270;
        Rect4 shadow = {{x, y + 6, 350, 240}, {0}, {0, 0, 0, 0.35f}, 16, 18, {0}}, card = {{x, y, 350, 240}, {0}, {1, 1, 1, 0.95f}, 14, 0.7f, {0}};
        [cards appendBytes:&shadow length:sizeof shadow], [cards appendBytes:&card length:sizeof card];
        for (int k = 0; k < 34; k++) {
            float u = (float)((k * 7 + i) % 16) / 16, v = (float)((k * 3) % 16) / 16;
            Rect4 g = {{x + 20 + (k % 17) * 18, y + 30 + (k / 17) * 40, 16, 24}, {u, v, u + 1 / 32.f, v + 1 / 21.f}, {0.1f, 0.1f, 0.1f, 1}, 0, 0, {0}};
            [text appendBytes:&g length:sizeof g];
        }
    }
    id<MTLBuffer> cards_buffer = [dev newBufferWithBytes:cards.bytes length:cards.length options:0], text_buffer = [dev newBufferWithBytes:text.bytes length:text.length options:0];
    return ^(id<MTLCommandBuffer> b) {
      float size[2] = {W, H}, low[2] = {400, 30};
      Rect4 whole = {{0, 0, W, H}, {0, 0, 1, 1}, {1, 1, 1, 1}, 0, 0, {0}}, bar = {{0, 0, W, 120}, {0, 0, 1, 1}, {1, 1, 1, 1}, 0, 0, {0}};
      Rect4 down = {{0, 0, 400, 30}, {0, 0, 1, 0.12f}, {1, 1, 1, 1}, 0, 0, {0}}, across = {{0, 0, 400, 30}, {0, 0, 1, 1}, {1, 1, 1, 1}, 0, 0, {0}}, tint = {{0, 0, W, 120}, {0}, {1, 1, 1, 0.3f}, 0, 0.5f, {0}};
      __block id<MTLRenderCommandEncoder> e = nil;
      void (^rect)(id<MTLRenderPipelineState>, const Rect4 *, id<MTLTexture>) = ^(id<MTLRenderPipelineState> p, const Rect4 *r, id<MTLTexture> t) {
        [e setRenderPipelineState:p], [e setVertexBytes:r length:sizeof *r atIndex:0], [e setFragmentTexture:t atIndex:0];
        [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
      };
      e = [b renderCommandEncoderWithDescriptor:pass(to, MTLLoadActionClear)];
      [e setVertexBytes:size length:sizeof size atIndex:1], [e setFragmentSamplerState:sampler atIndex:0];
      rect(picture, &whole, back);
      [e setRenderPipelineState:rounded], [e setVertexBuffer:cards_buffer offset:0 atIndex:0];
      [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4 instanceCount:24];
      [e setRenderPipelineState:glyphs], [e setVertexBuffer:text_buffer offset:0 atIndex:0], [e setFragmentTexture:atlas atIndex:0];
      [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4 instanceCount:408];
      [e endEncoding];
      for (int i = 0; i < 3; i++) {
          float by[2] = {i == 1 ? 1 / 400.f : 0, i == 2 ? 1 / 30.f : 0};
          e = [b renderCommandEncoderWithDescriptor:pass(i & 1 ? small1 : small0, MTLLoadActionDontCare)];
          [e setVertexBytes:low length:sizeof low atIndex:1], [e setFragmentBytes:by length:sizeof by atIndex:0], [e setFragmentSamplerState:sampler atIndex:0];
          rect(i ? blur : picture, i ? &across : &down, !i ? to : i & 1 ? small0 : small1);
          [e endEncoding];
      }
      e = [b renderCommandEncoderWithDescriptor:pass(to, MTLLoadActionLoad)];
      [e setVertexBytes:size length:sizeof size atIndex:1], [e setFragmentSamplerState:sampler atIndex:0];
      rect(picture, &bar, small0), rect(rounded, &tint, nil);
      [e endEncoding];
    };
}

typedef struct { float position[3], normal[3], uv[2]; } Vertex;
static void (^scene(NSUInteger samples))(id<MTLCommandBuffer>)
{
    enum { ACROSS = 60, DOWN = 32 };
    const float pi = (float)M_PI;
    NSMutableData *vertices = [NSMutableData data], *indices = [NSMutableData data];
    for (int y = 0; y <= DOWN; y++)
        for (int x = 0; x <= ACROSS; x++) {
            float a = (float)x / ACROSS * 2 * pi, b = (float)y / DOWN * pi, r = 1 + 0.06f * sinf(a * 8) * sinf(b * 7);
            Vertex v = {{r * cosf(a) * sinf(b), r * cosf(b), r * sinf(a) * sinf(b)}, {cosf(a) * sinf(b), cosf(b), sinf(a) * sinf(b)}, {4.f * x / ACROSS, 2.f * y / DOWN}};
            [vertices appendBytes:&v length:sizeof v];
        }
    for (int i = 0; i < 14 * 14; i++) {
        Vertex v = {{(i % 14 - 6.5f) * 0.6f, -1.1f, (i / 14 - 6.5f) * 0.6f}, {0, 1, 0}, {i % 14 * 0.5f, i / 14 * 0.5f}};
        [vertices appendBytes:&v length:sizeof v];
    }
    void (^grid)(int, int, int) = ^(int base, int w, int h) {
      for (int i = 0; i < w * h; i++) {
          uint16_t a = (uint16_t)(base + i / w * (w + 1) + i % w), c = (uint16_t)(a + w + 1), six[6] = {a, (uint16_t)(a + 1), c, (uint16_t)(a + 1), (uint16_t)(c + 1), c};
          [indices appendBytes:six length:sizeof six];
      }
    };
    grid(0, ACROSS, DOWN), grid((ACROSS + 1) * (DOWN + 1), 13, 13);
    id<MTLBuffer> v = [dev newBufferWithBytes:vertices.bytes length:vertices.length options:0], x = [dev newBufferWithBytes:indices.bytes length:indices.length options:0];
    id<MTLTexture> to = texture(MTLPixelFormatBGRA8Unorm, 800, 600, 1, NO, nil), many = samples > 1 ? texture(MTLPixelFormatBGRA8Unorm, 800, 600, samples, NO, nil) : nil,
                   depth = texture(MTLPixelFormatDepth32Float, 800, 600, samples, NO, nil);
    id<MTLTexture> skin = texture(MTLPixelFormatRGBA8Unorm_sRGB, 512, 512, 1, YES, ^(uint8_t *p, NSUInteger px, NSUInteger py) {
      BOOL odd = (px / 32 ^ py / 32) & 1;
      p[0] = odd ? 220 : 60, p[1] = odd ? 200 : 90 + px / 8, p[2] = odd ? 180 : 140, p[3] = 255;
    });
    id<MTLRenderPipelineState> p = pipeline(@"lit_vertex", @"lit_fragment", NO, samples, YES);
    MTLSamplerDescriptor *sd = [[MTLSamplerDescriptor alloc] init];
    sd.minFilter = sd.magFilter = MTLSamplerMinMagFilterLinear, sd.mipFilter = MTLSamplerMipFilterLinear, sd.sAddressMode = sd.tAddressMode = MTLSamplerAddressModeRepeat;
    id<MTLSamplerState> sampler = [dev newSamplerStateWithDescriptor:sd];
    MTLDepthStencilDescriptor *dd = [[MTLDepthStencilDescriptor alloc] init];
    dd.depthCompareFunction = MTLCompareFunctionLess, dd.depthWriteEnabled = YES;
    id<MTLDepthStencilState> ds = [dev newDepthStencilStateWithDescriptor:dd];
    __block int frame = 0;
    return ^(id<MTLCommandBuffer> b) {
      /* the camera goes around the ball, looking at it */
      float t = 0.02f * (float)frame++, c = cosf(t), s = sinf(t), f = 1.7f, near = 0.1f, far = 20, eye = 3.2f, k = far / (far - near);
      struct { float m[16], light[4], at[4]; } u = {{f * 0.75f * c, 0, -s * k, -s, 0, f, 0, 0, f * 0.75f * s, 0, c * k, c, 0, 0, (eye - near) * k, eye},
                                                    {2, 3, -2, 0}, {eye * s, 0, -eye * c, 0}};
      MTLRenderPassDescriptor *d = pass(many ?: to, MTLLoadActionClear);
      if (many)
          d.colorAttachments[0].resolveTexture = to, d.colorAttachments[0].storeAction = MTLStoreActionMultisampleResolve;
      d.depthAttachment.texture = depth, d.depthAttachment.loadAction = MTLLoadActionClear, d.depthAttachment.storeAction = MTLStoreActionDontCare, d.depthAttachment.clearDepth = 1;
      id<MTLRenderCommandEncoder> e = [b renderCommandEncoderWithDescriptor:d];
      [e setRenderPipelineState:p], [e setDepthStencilState:ds], [e setVertexBuffer:v offset:0 atIndex:0];
      [e setVertexBytes:&u length:sizeof u atIndex:1], [e setFragmentBytes:&u length:sizeof u atIndex:1], [e setFragmentTexture:skin atIndex:0], [e setFragmentSamplerState:sampler atIndex:0];
      [e drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:x.length / 2 indexType:MTLIndexTypeUInt16 indexBuffer:x indexBufferOffset:0];
      [e endEncoding];
    };
}

static void (^draws(NSUInteger samples, float size))(id<MTLCommandBuffer>)
{
    Vertex all[36];
    for (int i = 0; i < 36; i++) {
        static const int corner[6] = {0, 1, 2, 2, 1, 3};
        int side = i / 6, axis = side / 2, u = corner[i % 6] & 1, v = corner[i % 6] >> 1;
        float way = side & 1 ? 1 : -1, *p = all[i].position, *n = all[i].normal;
        p[axis] = way, p[(axis + 1) % 3] = 2.f * u - 1, p[(axis + 2) % 3] = 2.f * v - 1;
        n[axis] = way, n[(axis + 1) % 3] = n[(axis + 2) % 3] = 0, all[i].uv[0] = u, all[i].uv[1] = v;
    }
    id<MTLBuffer> v = [dev newBufferWithBytes:all length:sizeof all options:0];
    id<MTLTexture> to = texture(MTLPixelFormatBGRA8Unorm, 800, 600, 1, NO, nil), many = samples > 1 ? texture(MTLPixelFormatBGRA8Unorm, 800, 600, samples, NO, nil) : nil,
                   depth = texture(MTLPixelFormatDepth32Float, 800, 600, samples, NO, nil);
    id<MTLTexture> skin = texture(MTLPixelFormatRGBA8Unorm, 64, 64, 1, NO, ^(uint8_t *p, NSUInteger x, NSUInteger y) { p[0] = x * 4, p[1] = y * 4, p[2] = 99, p[3] = 255; });
    id<MTLRenderPipelineState> p = pipeline(@"lit_vertex", @"lit_fragment", NO, samples, YES);
    MTLSamplerDescriptor *sd = [[MTLSamplerDescriptor alloc] init];
    sd.minFilter = sd.magFilter = MTLSamplerMinMagFilterLinear;
    id<MTLSamplerState> sampler = [dev newSamplerStateWithDescriptor:sd];
    MTLDepthStencilDescriptor *dd = [[MTLDepthStencilDescriptor alloc] init];
    dd.depthCompareFunction = MTLCompareFunctionLess, dd.depthWriteEnabled = YES;
    id<MTLDepthStencilState> ds = [dev newDepthStencilStateWithDescriptor:dd];
    __block int frame = 0;
    return ^(id<MTLCommandBuffer> b) {
      MTLRenderPassDescriptor *d = pass(many ?: to, MTLLoadActionClear);
      if (many)
          d.colorAttachments[0].resolveTexture = to, d.colorAttachments[0].storeAction = MTLStoreActionMultisampleResolve;
      d.depthAttachment.texture = depth, d.depthAttachment.loadAction = MTLLoadActionClear, d.depthAttachment.storeAction = MTLStoreActionDontCare, d.depthAttachment.clearDepth = 1;
      id<MTLRenderCommandEncoder> e = [b renderCommandEncoderWithDescriptor:d];
      [e setRenderPipelineState:p], [e setDepthStencilState:ds], [e setVertexBuffer:v offset:0 atIndex:0], [e setFragmentTexture:skin atIndex:0], [e setFragmentSamplerState:sampler atIndex:0];
      frame++;
      for (int i = 0; i < 100; i++) {
          float t = 0.05f * (float)frame + (float)i, c = cosf(t) * size, s = sinf(t) * size, x = ((float)(i % 10) - 4.5f) * 0.19f, y = ((float)(i / 10) - 4.5f) * 0.19f;
          struct { float m[16], light[4], at[4]; } u = {{c * 0.75f, s * 0.4f, s, 0, 0, size, -s * 0.4f, 0, -s * 0.75f, c * 0.4f, c, 0, x, y, 0.5f, 1}, {2, 3, -2, 0}, {0, 0, -3, 0}};
          [e setVertexBytes:&u length:sizeof u atIndex:1], [e setFragmentBytes:&u length:sizeof u atIndex:1];
          [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:36];
      }
      [e endEncoding];
    };
}

static id<MTLComputePipelineState>
kernel(NSString *name)
{
    return [dev newComputePipelineStateWithFunction:[library newFunctionWithName:name] error:NULL];
}
static id<MTLTexture>
photo(void)
{
    return texture(MTLPixelFormatRGBA8Unorm, 1600, 1000, 1, NO, ^(uint8_t *p, NSUInteger x, NSUInteger y) { p[0] = x / 7, p[1] = y / 4, p[2] = (x * y) >> 6, p[3] = 255; });
}
static void (^image(void))(id<MTLCommandBuffer>)
{
    id<MTLTexture> in = photo(), mask = texture(MTLPixelFormatR8Unorm, 1600, 1000, 1, NO, ^(uint8_t *p, NSUInteger x, NSUInteger y) { *p = (x + y) / 11; });
    id<MTLTexture> t0 = texture(MTLPixelFormatRGBA16Float, 1600, 1000, 1, NO, nil), t1 = texture(MTLPixelFormatRGBA16Float, 1600, 1000, 1, NO, nil),
                   t2 = texture(MTLPixelFormatRGBA16Float, 1600, 1000, 1, NO, nil), out = texture(MTLPixelFormatRGBA8Unorm, 1600, 1000, 1, NO, nil);
    id<MTLComputePipelineState> color = kernel(@"color"), gauss = kernel(@"gauss"), blend = kernel(@"blend");
    return ^(id<MTLCommandBuffer> b) {
      float m[16] = {0.9f, 0.05f, 0, 0, 0.1f, 0.9f, 0.05f, 0, 0, 0.05f, 0.95f, 0, 0, 0, 0, 1}, w[9], sum = 0;
      for (int i = 0; i < 9; i++)
          w[i] = expf((float)(-i * i) / 18), sum += i ? 2 * w[i] : w[i];
      for (int i = 0; i < 9; i++)
          w[i] /= sum;
      id<MTLComputeCommandEncoder> e = [b computeCommandEncoder];
      const MTLSize all = MTLSizeMake(1600, 1000, 1), group = MTLSizeMake(32, 32, 1);
      [e setComputePipelineState:color], [e setTexture:in atIndex:0], [e setTexture:t0 atIndex:1], [e setBytes:m length:sizeof m atIndex:0], [e dispatchThreads:all threadsPerThreadgroup:group];
      [e setComputePipelineState:gauss], [e setBytes:w length:sizeof w atIndex:0];
      for (int i = 0; i < 2; i++) {
          int by[2] = {!i, i};
          [e setTexture:i ? t1 : t0 atIndex:0], [e setTexture:i ? t2 : t1 atIndex:1], [e setBytes:by length:sizeof by atIndex:1], [e dispatchThreads:all threadsPerThreadgroup:group];
      }
      [e setComputePipelineState:blend], [e setTexture:t0 atIndex:0], [e setTexture:t2 atIndex:1], [e setTexture:mask atIndex:2], [e setTexture:out atIndex:3], [e dispatchThreads:all threadsPerThreadgroup:group];
      [e endEncoding];
    };
}
static void (^mps(void))(id<MTLCommandBuffer>)
{
    id<MTLTexture> in = photo(), out = texture(MTLPixelFormatRGBA8Unorm, 1600, 1000, 1, NO, nil);
    MPSImageGaussianBlur *k = [[MPSImageGaussianBlur alloc] initWithDevice:dev sigma:6];
    return ^(id<MTLCommandBuffer> b) { [k encodeToCommandBuffer:b sourceTexture:in destinationTexture:out]; };
}

static double
seconds(struct timeval t)
{
    return (double)t.tv_sec + t.tv_usec / 1e6;
}
static int
order(const void *a, const void *b)
{
    return *(const double *)a < *(const double *)b ? -1 : 1;
}
static void
measure(const char *name, int frames, void (^draw)(id<MTLCommandBuffer>))
{
    double wall[1000], cpu[1000], work[1000];
    frames = MIN(frames, 1000);
    for (int i = -2; i < frames; i++) {
        @autoreleasepool {
            struct rusage from, to;
            struct rusage_info_v4 before = {}, after = {};
            getrusage(RUSAGE_SELF, &from), proc_pid_rusage(getpid(), RUSAGE_INFO_V4, (rusage_info_t *)&before);
            CFTimeInterval at = CFAbsoluteTimeGetCurrent();
            id<MTLCommandBuffer> b = [queue commandBuffer];
            draw(b);
            [b commit], [b waitUntilCompleted];
            if (b.error)
                printf("%s\n", b.error.localizedDescription.UTF8String), exit(1);
            getrusage(RUSAGE_SELF, &to), proc_pid_rusage(getpid(), RUSAGE_INFO_V4, (rusage_info_t *)&after);
            if (i >= 0)
                work[i] = (double)(after.ri_instructions - before.ri_instructions) / 1e6, wall[i] = 1000 * (CFAbsoluteTimeGetCurrent() - at),
                cpu[i] = 1000 * (seconds(to.ru_utime) + seconds(to.ru_stime) - seconds(from.ru_utime) - seconds(from.ru_stime));
        }
    }
    qsort(wall, (size_t)frames, sizeof *wall, order), qsort(cpu, (size_t)frames, sizeof *cpu, order), qsort(work, (size_t)frames, sizeof *work, order);
    printf("%-7s %6.1f ms, %6.1f ms on all CPUs, %5.0f million instructions\n", name, wall[frames / 2], cpu[frames / 2], work[frames / 2]);
}

int
main(int argc, char **argv)
{
    @autoreleasepool {
        dev = TEST_DEVICE_FOR("bench");
        queue = [dev newCommandQueue];
        NSError *e = nil;
        if (!(library = [dev newLibraryWithSource:kSource options:nil error:&e]))
            return printf("%s\n", e.localizedDescription.UTF8String), 1;
        const char *only = argc > 1 ? argv[1] : NULL;
        int frames = argc > 2 ? MAX(atoi(argv[2]), 1) : 30;
#define SCENE(name, block) \
    if (!only || !strcmp(only, name)) measure(name, frames, block)
        SCENE("ui", ui());
        SCENE("scene", scene(4));
        SCENE("scene1", scene(1));
        SCENE("draws", draws(1, 0.1f));
        SCENE("draws4", draws(4, 0.1f));
        SCENE("tiny", draws(1, 0.01f));
        SCENE("image", image());
        SCENE("mps", mps());
    }
    return 0;
}
