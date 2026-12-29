/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Metal's dynamic libraries: made from source and by Metal's tools, linked with, found by their install names, given to a pipeline, saved and loaded.
 * Which body a name gets, how structures, matrices, textures and pointers go from one library to another, and what's said when something is missing.
 */
#import "metal-device.h"
#import <Foundation/Foundation.h>
#include <mach-o/getsect.h>
#include <mach-o/ldsyms.h>

static id<MTLDevice> dev;
static NSString *folder;
static NSString *at(NSString *name) { return [folder stringByAppendingPathComponent:name]; }

static NSString *
said(NSError *e)
{
    if (!e) return @"no error";
    /* (a driver has its own domain for what it can't link) */
    if ([e.localizedDescription hasPrefix:@"Undefined symbols:"]) return [NSString stringWithFormat:@"undefined: %@", [e.localizedDescription componentsSeparatedByString:@"\n"][1]];
    NSString *s = [NSString stringWithFormat:@"%@ %ld: %@", e.domain, (long)e.code, e.localizedDescription];
    s = [s stringByReplacingOccurrencesOfString:folder withString:@"(folder)"];
    return [s stringByReplacingOccurrencesOfString:NSBundle.mainBundle.executablePath.stringByDeletingLastPathComponent withString:@"(program)"];
}
static id<MTLLibrary>
library(NSString *source, NSString *name, NSArray *uses)
{
    MTLCompileOptions *o = [[MTLCompileOptions alloc] init];
    if (name) o.libraryType = MTLLibraryTypeDynamic, o.installName = name;
    o.libraries = uses;
    NSError *e = nil;
    id<MTLLibrary> l = [dev newLibraryWithSource:[@"#include <metal_stdlib>\nusing namespace metal;\n" stringByAppendingString:source] options:o error:&e];
    if (!l || e) printf("source: %s, %s\n", l ? "made" : "nil", said(e).UTF8String);
    return l;
}
static id<MTLDynamicLibrary>
dynamic(NSString *source, NSString *name, NSArray *uses, BOOL save)
{
    NSError *e = nil;
    id<MTLLibrary> l = library(source, name, uses);
    id<MTLDynamicLibrary> d = l ? [dev newDynamicLibrary:l error:&e] : nil;
    if (e || !d) printf("dynamic library: %s\n", said(e).UTF8String);
    if (save && ![d serializeToURL:[NSURL fileURLWithPath:name] error:&e]) printf("not saved: %s\n", said(e).UTF8String);
    return d;
}
static NSString *const kGo = @"kernel void go(device float *out [[buffer(0)]], uint i [[thread_position_in_grid]]) { out[i] = f(i); }";

static void
run(const char *what, id<MTLLibrary> l, NSString *name, NSArray *preloaded)
{
    MTLComputePipelineDescriptor *d = [[MTLComputePipelineDescriptor alloc] init];
    d.computeFunction = [l newFunctionWithName:name];
    if (preloaded) d.preloadedLibraries = preloaded;
    NSError *e = nil;
    id<MTLComputePipelineState> p = d.computeFunction ? [dev newComputePipelineStateWithDescriptor:d options:0 reflection:nil error:&e] : nil;
    printf("%s:", what);
    if (p) {
        id<MTLBuffer> out = [dev newBufferWithLength:64 options:0];
        id<MTLCommandBuffer> b = [[dev newCommandQueue] commandBuffer];
        id<MTLComputeCommandEncoder> c = [b computeCommandEncoder];
        [c setComputePipelineState:p], [c setBuffer:out offset:0 atIndex:0], [c dispatchThreads:MTLSizeMake(8, 1, 1) threadsPerThreadgroup:MTLSizeMake(8, 1, 1)];
        [c endEncoding], [b commit], [b waitUntilCompleted];
        for (int i = 0; i < 8; i++) printf(" %g", (double)((float *)out.contents)[i]);
    }
    printf("%s (%s)\n", p ? "" : " no pipeline", said(e).UTF8String);
}

static void
making(void)
{
    MTLCompileOptions *o = [[MTLCompileOptions alloc] init];
    printf("supported %d, options: type %ld, name %s, libraries %s\n", dev.supportsDynamicLibraries, (long)o.libraryType, o.installName.UTF8String ?: "none", o.libraries ? "some" : "none");
    o.libraryType = MTLLibraryTypeDynamic;
    NSError *e = nil;
    id<MTLLibrary> l = [dev newLibraryWithSource:@"float f(float v) { return v; }" options:o error:&e];
    printf("without a name: %s, %s\n", l ? "made" : "nil", said(e).UTF8String);
    l = library(@"namespace a { [[visible]] float x(float v) { return v; } [[visible, host_name(\"named\")]] float y(float v) { return v; } static float z(float v) { return v; }\n"
                 "inline float w(float v) { return v; } float u(half2 h, device half2 *p, thread int &i, constant float3 *c, threadgroup uint *t, texture2d<float> x, float2x3 m) { return 1; } }\n"
                 "template <typename T> T tt(T v) { return v; } template float tt<float>(float); struct M { float m(float v); }; float M::m(float v) { return v; }\n"
                 "constant int g = 5; int gg() { return g + int(tt<int>(4)); } extern float only_declared(float); kernel void k() {}", @"/x", nil);
    printf("type %ld, name %s\n", (long)l.type, l.installName.UTF8String);
    for (NSString *n in [l.functionNames sortedArrayUsingSelector:@selector(compare:)]) printf("  %s\n", n.UTF8String);
    l = library(@"constant int k = 1;", @"/x", nil);
    printf("nothing in it: %s, %lu functions\n", l ? "made" : "nil", (unsigned long)l.functionNames.count);
    l = library(@"kernel void k() {}", nil, nil);
    printf("an executable: type %ld, name %s\n", (long)l.type, l.installName.UTF8String);
    e = nil;
    id<MTLDynamicLibrary> d = [dev newDynamicLibrary:l error:&e];
    printf("a dynamic library of it: %s, %s\n", d ? "made" : "nil", said(e).UTF8String);
    library(@"extern float f(float); extern int g(int); kernel void b(device float *o) { *o = f(1) + g(2); } float h(float x) { return f(x); }", nil, nil);
    library(@"extern float nowhere(float); float z(float v) { return nowhere(v); }", @"/x", nil);
    d = dynamic(@"float f(float v) { return v; }", @"/some/where", nil, NO);
    d.label = @"called";
    printf("name %s, label %s, device %d\n", d.installName.UTF8String, d.label.UTF8String, d.device == dev);
}

static void
finding(void)
{
    id<MTLDynamicLibrary> a = dynamic(@"float f(float v) { return v + 10; }", at(@"a"), nil, YES), b = dynamic(@"float f(float v) { return v + 20; }", at(@"b"), nil, YES);
    NSString *use = [@"extern float f(float); " stringByAppendingString:kGo];
    id<MTLLibrary> u = library(use, nil, @[ a ]);
    run("linked", u, @"go", nil), run("another given", u, @"go", @[ b ]), run("both given", u, @"go", @[ b, a ]);
    run("linked with two", library(use, nil, (@[ b, a ])), @"go", nil), run("the other way", library(use, nil, (@[ a, b ])), @"go", nil);
    id<MTLLibrary> own = library([@"float f(float v) { return v; } " stringByAppendingString:kGo], nil, @[ a ]);
    run("its own", own, @"go", nil), run("its own, another given", own, @"go", @[ b ]);
    id<MTLDynamicLibrary> c = dynamic(@"float g(float v) { return v * 2; } float f(float v) { return g(v); }", at(@"c"), nil, YES), g = dynamic(@"float g(float v) { return v * 100; }", at(@"g"), nil, YES);
    run("what the library calls itself", library(use, nil, @[ c ]), @"go", @[ g ]);
    id<MTLDynamicLibrary> q = dynamic(@"extern float f(float); float quarter(float v) { return f(f(v)); }", at(@"q"), @[ a ], YES);
    id<MTLLibrary> chain = library(@"extern float quarter(float); kernel void go(device float *out [[buffer(0)]], uint i [[thread_position_in_grid]]) { out[i] = quarter(i); }", nil, @[ q ]);
    run("a chain", chain, @"go", nil), run("a chain, another given", chain, @"go", @[ b ]);
    unlink(at(@"a").fileSystemRepresentation);
    run("the chain's end gone", chain, @"go", nil), run("gone, but given", u, @"go", @[ a ]);
    run("never asked for", library([@"extern float f(float); kernel void go(device float *out [[buffer(0)]], uint i [[thread_position_in_grid]]) { out[i] = i; }" copy], nil, @[ a ]), @"go", nil);
    run("no file has the name", library(use, nil, @[ dynamic(@"float f(float v) { return v; }", @"@loader_path/none", nil, NO) ]), @"go", nil);
    id<MTLLibrary> memory = library([@"extern float f(float); kernel void go(device float *out [[buffer(0)]], uint i [[thread_position_in_grid]]) { out[i] = i; }" copy], nil,
                                    @[ dynamic(@"float f(float v) { return v; }", @"@loader_path/none", nil, NO) ]);
    run("next to nothing", memory, @"go", nil);
}

static void
files(void)
{
    NSError *e = nil;
    id<MTLDynamicLibrary> d = dynamic(@"constant float t[2] = {3, 4}; float f(float v) { return v + t[int(v) & 1]; }", at(@"saved"), nil, NO);
    NSURL *url = [NSURL fileURLWithPath:at(@"saved")];
    BOOL ok = [d serializeToURL:url error:&e];
    printf("saved %d %s\n", ok, said(e).UTF8String);
    ok = [d serializeToURL:[NSURL fileURLWithPath:@"/nowhere/at/all"] error:&e];
    printf("saved nowhere %d %s\n", ok, said(e).UTF8String);
    e = nil;
    id<MTLDynamicLibrary> back = [dev newDynamicLibraryWithURL:url error:&e];
    printf("loaded: %s, %s\n", [back.installName isEqual:url.path] ? "its name" : "another", said(e).UTF8String);
    run("linked with what was loaded", library([@"extern float f(float); " stringByAppendingString:kGo], nil, @[ back ]), @"go", nil);
    e = nil;
    id<MTLLibrary> l = [dev newLibraryWithURL:url error:&e];
    printf("as a library: type %ld, %s, %s\n", (long)l.type, [l.functionNames componentsJoinedByString:@" "].UTF8String, said(e).UTF8String);
    e = nil;
    back = [dev newDynamicLibraryWithURL:[NSURL fileURLWithPath:at(@"none")] error:&e];
    printf("no file: %s, %s\n", back ? "made" : "nil", said(e).UTF8String);
    [@"rubbish" writeToFile:at(@"rubbish") atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    e = nil;
    back = [dev newDynamicLibraryWithURL:[NSURL fileURLWithPath:at(@"rubbish")] error:&e];
    printf("rubbish: %s, %s\n", back ? "made" : "nil", said(e).UTF8String);
}

/* What Metal's tools made, and source that calls it. */
static void
tools(void)
{
    NSError *e = nil;
    for (NSString *name in @[ @"lib", @"use" ]) {
        unsigned long size = 0;
        const uint8_t *bytes = getsectiondata(&_mh_execute_header, "__DATA", name.UTF8String, &size);
        [[NSData dataWithBytes:bytes length:size] writeToFile:at([name stringByAppendingString:@".metallib"]) atomically:YES];
    }
    id<MTLDynamicLibrary> d = [dev newDynamicLibraryWithURL:[NSURL fileURLWithPath:at(@"lib.metallib")] error:&e];
    printf("the tools' library: %s, %s\n", d.installName.UTF8String, said(e).UTF8String);
    id<MTLLibrary> use = [dev newLibraryWithURL:[NSURL fileURLWithPath:at(@"use.metallib")] error:&e];
    printf("the tools' program: type %ld, name %s\n", (long)use.type, use.installName.UTF8String);
    run("it runs", use, @"go", nil), run("what needs nothing", use, @"alone", nil);
    /* (macOS ends an app that loads a program as a dynamic library) */

    /* (a source finds it by the same name: next to the library that asks, which is no file here; so it's given one) */
    d = [dev newDynamicLibraryWithURL:[NSURL fileURLWithPath:at(@"lib.metallib")] error:NULL];
    id<MTLLibrary> l = library(
        @"struct Pair { float a; float4 b; }; struct Mixed { float2 a; int b; bool c; }; struct Turned { float2x2 m; };\n"
         "[[visible]] float scaled(float v, uint i); extern float half_of(float v); extern Pair swapped(Pair p, float add); extern float mixed(Mixed m, half2 h, uchar q); extern Turned turned(Turned t, array<float, 3> z);\n"
         "extern float4x4 larger(float4x4 m, float by); namespace deep { extern float3 kept(float3 a, thread float3 &b, device float *d, constant uint &k, threadgroup uint *t); }\n"
         "extern float4 looked(texture2d<float> t, sampler s, float2 at); extern float4 looked(array<texture2d<float>, 2> t, uint i);\n"
         "[[visible]] float again(float v, uint i) { return scaled(v, i) + half_of(v); }\n"
         "Pair pairs(Pair p, float v) { return swapped(p, v); }\n"
         "float mixes(float v) { return mixed({float2(v, 2), 3, v > 0}, half2(v, 1), 7) + mixed({1, 2, false}, 1, 1); }\n"
         "float turns(float v) { Turned t = {float2x2(1, 2, 3, v)}; array<float, 3> z = {1, 2, 3}; Turned r = turned(t, z); return r.m[0][0] + 10 * r.m[0][1] + 100 * r.m[1][0] + 1000 * r.m[1][1]; }\n"
         "float larges(float v) { float4x4 m = larger(float4x4(v), 3); return m[0][0] + m[3][3] + m[0][1]; }\n"
         "float deeps(float v, device float *d, constant uint &k, threadgroup uint *t) { float3 b; float3 a = deep::kept(float3(v, 1, 2), b, d, k, t); return a.x + a.y + b.z + *t; }\n"
         "float4 looks(texture2d<float> t, texture2d<float> u, uint i) { array<texture2d<float>, 2> all = {t, u}; constexpr sampler s(filter::linear); return looked(t, s, float2(0.5, i / 8.0)) + looked(all, i & 1); }\n"
         "struct How { sampler s; float by; };\n"
         "float4 near(texture2d<float> t, How h, float2 at) { return t.sample(h.s, at) * h.by; }\n",
        at(@"middle"), @[ d ]);
    id<MTLDynamicLibrary> middle = [dev newDynamicLibrary:l error:&e];
    [middle serializeToURL:[NSURL fileURLWithPath:at(@"middle")] error:NULL];
    l = library(@"struct Pair { float a; float4 b; }; [[visible]] float again(float v, uint i); extern Pair pairs(Pair p, float v); extern float mixes(float v); extern float turns(float v); extern float larges(float v);\n"
                 "extern float deeps(float v, device float *d, constant uint &k, threadgroup uint *t); extern float4 looks(texture2d<float> t, texture2d<float> u, uint i);\n"
                 "struct How { sampler s; float by; }; extern float4 near(texture2d<float> t, How h, float2 at);\n"
                 "kernel void go(device float4 *out [[buffer(0)]], constant uint &k [[buffer(1)]], device float *d [[buffer(2)]], texture2d<float> t [[texture(0)]], texture2d<float> u [[texture(1)]], uint i [[thread_position_in_grid]]) {\n"
                 "  threadgroup uint g; Pair p = pairs({float(i), float4(1, 2, 3, i)}, 5); out[i * 3] = float4(again(i, i), p.a, p.b.x, p.b.w); out[i * 3 + 1] = float4(mixes(i), turns(i), larges(i), deeps(i, d + i, k, &g)); constexpr sampler s(filter::nearest); out[i * 3 + 2] = looks(t, u, i) + near(t, {s, 1000}, float2(0.75, i / 8.0)); }\n",
                nil, @[ middle ]);
    id<MTLFunction> f = [l newFunctionWithName:@"go"];
    e = nil;
    id<MTLComputePipelineState> p = f ? [dev newComputePipelineStateWithFunction:f error:&e] : nil;
    printf("source with the tools' library: %s\n", said(e).UTF8String);
    if (!p) return;
    id<MTLBuffer> out = [dev newBufferWithLength:8 * 48 options:0], more = [dev newBufferWithLength:32 options:0];
    id<MTLCommandBuffer> b = [[dev newCommandQueue] commandBuffer];
    id<MTLComputeCommandEncoder> c = [b computeCommandEncoder];
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA32Float width:2 height:2 mipmapped:NO];
    for (int i = 0; i < 2; i++) {
        id<MTLTexture> t = [dev newTextureWithDescriptor:td];
        float texels[16];
        for (int k = 0; k < 16; k++) texels[k] = (float)(k + 100 * i);
        [t replaceRegion:MTLRegionMake2D(0, 0, 2, 2) mipmapLevel:0 withBytes:texels bytesPerRow:32];
        [c setTexture:t atIndex:(NSUInteger)i];
    }
    uint32_t k = 4;
    [c setComputePipelineState:p], [c setBuffer:out offset:0 atIndex:0], [c setBytes:&k length:4 atIndex:1], [c setBuffer:more offset:0 atIndex:2];
    [c dispatchThreads:MTLSizeMake(8, 1, 1) threadsPerThreadgroup:MTLSizeMake(8, 1, 1)], [c endEncoding], [b commit], [b waitUntilCompleted];
    const float *r = out.contents;
    for (int i = 0; i < 8; i++) {
        for (int n = 0; n < 12; n++) printf(" %g", (double)*r++);
        printf(" | %g\n", (double)((float *)more.contents)[i]);
    }
}

static void
drawing(void)
{
    printf("in render pipelines: %d\n", dev.supportsRenderDynamicLibraries);
    id<MTLDynamicLibrary> v = dynamic(@"float4 place(uint i) { return float4(i & 1 ? 3 : -1, i & 2 ? 3 : -1, 0, 1); }", at(@"v"), nil, YES), f = dynamic(@"float4 paint(float2 p) { return float4(p / 4, 0.5, 1); }", at(@"f"), nil, YES),
                          other = dynamic(@"float4 paint(float2 p) { return float4(1, p.yx / 4, 1); }", at(@"other"), nil, NO);
    id<MTLLibrary> l = library(@"extern float4 place(uint i); extern float4 paint(float2 p); struct V { float4 at [[position]]; };\n"
                                "vertex V corner(uint i [[vertex_id]]) { return {place(i)}; } fragment float4 color(V in [[stage_in]]) { return paint(in.at.xy); }", nil, (@[ v, f ]));
    for (int given = 0; given < 2; given++) {
        MTLRenderPipelineDescriptor *d = [[MTLRenderPipelineDescriptor alloc] init];
        d.vertexFunction = [l newFunctionWithName:@"corner"], d.fragmentFunction = [l newFunctionWithName:@"color"];
        d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
        if (given) d.fragmentPreloadedLibraries = @[ other ];
        NSError *e = nil;
        id<MTLRenderPipelineState> p = [dev newRenderPipelineStateWithDescriptor:d error:&e];
        if (!p) {
            printf("%s\n", said(e).UTF8String);
            return;
        }
        MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:4 height:4 mipmapped:NO];
        td.usage = MTLTextureUsageRenderTarget;
        id<MTLTexture> t = [dev newTextureWithDescriptor:td];
        MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.colorAttachments[0].texture = t, pass.colorAttachments[0].loadAction = MTLLoadActionClear, pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        id<MTLCommandBuffer> b = [[dev newCommandQueue] commandBuffer];
        id<MTLRenderCommandEncoder> r = [b renderCommandEncoderWithDescriptor:pass];
        [r setRenderPipelineState:p], [r drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3], [r endEncoding], [b commit], [b waitUntilCompleted];
        uint8_t px[64];
        [t getBytes:px bytesPerRow:16 fromRegion:MTLRegionMake2D(0, 0, 4, 4) mipmapLevel:0];
        for (int i = 0; i < 64; i++) printf("%02x%s", px[i], i % 16 == 15 ? "\n" : i % 4 == 3 ? " " : "");
    }
}

int
main(void)
{
    @autoreleasepool {
        dev = TEST_DEVICE();
        if (!dev) {
            printf("no device\n");
            return 1;
        }
        char name[] = "/tmp/finch-metal-dynamic.XXXXXX";
        folder = @(mkdtemp(name));
        making(), finding(), files(), tools(), drawing();
        [NSFileManager.defaultManager removeItemAtPath:folder error:NULL];
    }
    return 0;
}
