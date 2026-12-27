/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-metal-source-test: Metal's language, compiled from its source while the program runs, on
 * Apple's Metal and on Finch's software device (it asks for it): what programs then draw and work
 * out, what compile options change, and how errors are worded (programs read those: a line, a
 * column and a message).
 */
#import <Metal/Metal.h>
#include <dlfcn.h>

static id<MTLDevice> dev;
static id<MTLCommandQueue> queue;

/* What's said of a source that's wrong, without the lines that show it. */
static void
messages(NSError *e)
{
    if (!e)
        return;
    printf("  %s %ld\n", e.domain.UTF8String, (long)e.code);
    for (NSString *line in [e.localizedDescription componentsSeparatedByString:@"\n"])
        if ([line containsString:@": error: "] || [line containsString:@": warning: "] || [line containsString:@": note: "] || [line hasPrefix:@"error: "])
            printf("  %s\n", line.UTF8String);
}
static id<MTLLibrary>
library(const char *name, NSString *source, MTLCompileOptions *options)
{
    NSError *error = nil;
    id<MTLLibrary> l = [dev newLibraryWithSource:source options:options error:&error];
    printf("%s: %s %s\n", name, l ? "compiled" : "not compiled", l ? [[l.functionNames sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@" "].UTF8String : "");
    messages(error);
    return l;
}

static void
pair(void)
{
    id<MTLLibrary> l = library("pair",
                               @"#include <metal_stdlib>\nusing namespace metal;\n"
                                "struct Out { float4 at [[position]]; float4 color; };\n"
                                "vertex Out corner(uint i [[vertex_id]], constant float4 *colors [[buffer(0)]]) {\n"
                                "    float2 p = float2(i == 1 ? 3 : -1, i == 2 ? 3 : -1);\n    return {float4(p, 0, 1), colors[i]};\n}\n"
                                "fragment float4 fill(Out in [[stage_in]]) { return in.color; }\n",
                               nil);
    if (!l)
        return;
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [l newFunctionWithName:@"corner"], d.fragmentFunction = [l newFunctionWithName:@"fill"];
    d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
    NSError *error = nil;
    id<MTLRenderPipelineState> state = [dev newRenderPipelineStateWithDescriptor:d error:&error];
    if (!state) {
        printf("no pipeline: %s\n", error.localizedDescription.UTF8String);
        return;
    }
    MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:16 height:16 mipmapped:NO];
    t.usage = MTLTextureUsageRenderTarget, t.storageMode = MTLStorageModeShared;
    id<MTLTexture> image = [dev newTextureWithDescriptor:t];
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor new];
    pass.colorAttachments[0].texture = image, pass.colorAttachments[0].loadAction = MTLLoadActionClear, pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLCommandBuffer> c = [queue commandBuffer];
    id<MTLRenderCommandEncoder> e = [c renderCommandEncoderWithDescriptor:pass];
    float colors[12] = {1, 0, 0, 1, 0, 1, 0, 1, 0, 0, 1, 1};
    [e setRenderPipelineState:state];
    [e setVertexBytes:colors length:sizeof colors atIndex:0];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [e endEncoding], [c commit], [c waitUntilCompleted];
    uint32_t p[256];
    [image getBytes:p bytesPerRow:64 fromRegion:MTLRegionMake2D(0, 0, 16, 16) mipmapLevel:0];
    for (int y = 0; y < 16; y += 5, puts(""))
        for (int x = 0; x < 16; x += 5)
            printf(" %08x", p[y * 16 + x]);
}

/* Runs a kernel over eight threads and shows the words it leaves. */
static void
work(const char *name, NSString *function, NSString *source, MTLCompileOptions *options, MTLFunctionConstantValues *values)
{
    id<MTLLibrary> l = library(name, source, options);
    NSError *error = nil;
    id<MTLFunction> f = !l ? nil : values ? [l newFunctionWithName:function constantValues:values error:&error] : [l newFunctionWithName:function];
    id<MTLComputePipelineState> state = f ? [dev newComputePipelineStateWithFunction:f error:&error] : nil;
    if (!state) {
        if (l)
            printf("  no pipeline: %s\n", error.localizedDescription.UTF8String);
        return;
    }
    id<MTLBuffer> out = [dev newBufferWithLength:256 options:0];
    id<MTLCommandBuffer> c = [queue commandBuffer];
    id<MTLComputeCommandEncoder> e = [c computeCommandEncoder];
    [e setComputePipelineState:state], [e setBuffer:out offset:0 atIndex:0];
    [e dispatchThreads:MTLSizeMake(8, 1, 1) threadsPerThreadgroup:MTLSizeMake(8, 1, 1)];
    [e endEncoding], [c commit], [c waitUntilCompleted];
    printf(" ");
    for (int i = 0; i < 8; i++)
        printf(" %x", ((const uint32_t *)out.contents)[i]);
    puts("");
}

static void
options(void)
{
    NSString *head = @"#include <metal_stdlib>\nusing namespace metal;\nkernel void k(device uint *out [[buffer(0)]], uint i [[thread_position_in_grid]]) { ";
    MTLCompileOptions *o = [MTLCompileOptions new];
    printf("options: %lx %ld %ld %d %d\n", (unsigned long)o.languageVersion, (long)o.mathMode, (long)o.mathFloatingPointFunctions, o.fastMathEnabled, o.preserveInvariance);
    work("version", @"k", [head stringByAppendingString:@"out[i] = __METAL_VERSION__; }"], nil, nil);
    static const struct { MTLLanguageVersion version; const char *name; } versions[] = {
        {MTLLanguageVersion2_0, "2.0"}, {MTLLanguageVersion2_4, "2.4"}, {MTLLanguageVersion3_0, "3.0"}, {MTLLanguageVersion3_2, "3.2"}, {MTLLanguageVersion4_0, "4.0"}};
    for (size_t i = 0; i < sizeof versions / sizeof *versions; i++) {
        o.languageVersion = versions[i].version;
        work(versions[i].name, @"k", [head stringByAppendingString:@"out[i] = __METAL_VERSION__ * 10 + (__cplusplus > 201500); }"], o, nil);
    }
    o = [MTLCompileOptions new];
    o.preprocessorMacros = @{@"ONE" : @1, @"TEXT" : @"i * 3", @"EMPTY" : @""};
    work("macros", @"k", [head stringByAppendingString:@"out[i] = ONE + (TEXT) EMPTY; }"], o, nil);
    o.preprocessorMacros = @{@"ONE" : @1, @"TEXT" : @"\"i * 3\"", @"EMPTY" : @"", @"F(x)" : @"x+2"};
    work("quoted macros", @"k", [head stringByAppendingString:@"out[i] = ONE + (TEXT) EMPTY + F(0x100); }"], o, nil);
    static const struct { MTLMathMode mode; const char *name; } modes[] = {{MTLMathModeSafe, "safe"}, {MTLMathModeRelaxed, "relaxed"}, {MTLMathModeFast, "fast"}};
    for (size_t i = 0; i < 3; i++) {
        o = [MTLCompileOptions new];
        o.mathMode = modes[i].mode;
        work(modes[i].name, @"k", [head stringByAppendingString:@"\n#ifdef __FAST_MATH__\nout[i] = 1000;\n#else\nout[i] = 0;\n#endif\nout[i] += __FINITE_MATH_ONLY__ * 100; }"], o, nil);
    }
    o = [MTLCompileOptions new];
    o.mathMode = MTLMathModeSafe;
    work("nothing's a number", @"k", [head stringByAppendingString:@"float x = as_type<float>(0x7fc00000u + i); out[i] = isnan(x) + 2 * (x == x) + 4 * (x < 1) + 8 * !(x < 1); }"], o, nil);
}

static void
constants(void)
{
    NSString *source = @"#include <metal_stdlib>\nusing namespace metal;\n"
                        "constant int size [[function_constant(0)]];\nconstant float2 pair [[function_constant(1)]];\nconstant bool hasSize = is_function_constant_defined(size);\n"
                        "constant int used = hasSize ? size : 77;\nconstant int table[] = {3, 1, 4, 1, 5, 9, 2, 6};\n"
                        "template <int N> struct Times { static int of(int x) { return x * N; } };\n"
                        "kernel void k(device uint *out [[buffer(0)]], uint i [[thread_position_in_grid]]) {\n"
                        "    if (i < 4) out[i] = used + i; else out[i] = Times<5>::of(table[i]) + (is_function_constant_defined(pair) ? int(pair.y) : -1);\n}\n";
    MTLFunctionConstantValues *v = [MTLFunctionConstantValues new];
    work("constants, none", @"k", source, nil, v);
    int size = 1000;
    float pair[2] = {1, 500};
    [v setConstantValue:&size type:MTLDataTypeInt atIndex:0];
    work("constants, one", @"k", source, nil, v);
    [v setConstantValue:pair type:MTLDataTypeFloat2 withName:@"pair"];
    work("constants, both", @"k", source, nil, v);
    id<MTLLibrary> l = library("constants", source, nil);
    NSDictionary *all = [l newFunctionWithName:@"k"].functionConstantsDictionary;
    for (NSString *name in [all.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        MTLFunctionConstant *c = all[name];
        printf("  %s %ld %lu %d\n", c.name.UTF8String, (long)c.type, (unsigned long)c.index, c.required);
    }
}

static void
names(void)
{
    work("in a namespace", @"a::b::k", @"namespace a { namespace b { kernel void k(device uint *out [[buffer(0)]], uint i [[thread_position_in_grid]]) { out[i] = i + 1; } } }", nil, nil);
    work("a template's", @"halves", @"template <typename T> kernel void k(device uint *out [[buffer(0)]], uint i [[thread_position_in_grid]]) { out[i] = sizeof(T) + i; }\n"
                                     "template [[host_name(\"halves\")]] kernel void k<half>(device uint *, uint);\ntemplate [[host_name(\"floats\")]] kernel void k<float>(device uint *, uint);", nil, nil);
    library("empty", @"", nil);
    library("no functions", @"struct A { float x; };", nil);
}

/* What's wrong, and how that's said. */
static void
errors(void)
{
    static const char *const sources[][2] = {
        {"a name", "vertex float4 f(uint i [[vertex_id]]) { return x; }"},
        {"no semicolon", "fragment float4 f() {\n    float4 a = 1\n    return a;\n}"},
        {"a type", "kernel void k(device int *a [[buffer(0)]]) { wrong b; a[0] = 1; }"},
        {"an error of its own", "#error no\n"},
        {"no such file", "#include <nothing>\n"},
        {"two errors", "kernel void k(device int *a [[buffer(0)]]) {\n    a[0] = b;\n    a[1] = c;\n}"},
        {"same name", "kernel void k(device int *a) { a[0]=1; }\nkernel void k(device int *a, device int *b) { a[0]=1; }"},
        {"kernel's result", "kernel int k(device int *a) { return 1; }"},
        {"no attribute", "kernel void k(int a) { }"},
        {"outside", "float4 g;\nkernel void k() { }"},
        {"no value", "constant float g;\nkernel void k() { }"},
        {"changed constant", "constant float g = 1;\nkernel void k() { g = 2; }"},
        {"another space", "kernel void k(device int *a [[buffer(0)]]) { thread int *p = a; }"},
        {"same place", "kernel void k(device int *a [[buffer(0)]], device int *b [[buffer(0)]]) { }"},
        {"no such place", "kernel void k(device int *a [[buffer(40)]]) { }"},
        {"another vector", "kernel void k(device float3 *a [[buffer(0)]]) { float4 b = a[0]; }"},
        {"no component", "kernel void k(device float3 *a [[buffer(0)]]) { a->xq = 1; }"},
        {"no member", "#include <metal_stdlib>\nstruct S { int x; };\nkernel void k(device S *a [[buffer(0)]]) { a->y = 1; }"},
        {"double", "kernel void k() { double x; }"},
        {"new", "kernel void k() { new int; }"},
        {"goto", "kernel void k() { x: goto x; }"},
        {"try", "kernel void k() { try { } catch (...) { } }"},
        {"virtual", "struct S { virtual void f(); };\nkernel void k() { }"},
        {"static", "kernel void k() { static int x; }"},
        {"position's type", "fragment float4 f(uint2 a [[position]]) { return 1; }"},
        {"a texture's place", "kernel void k(device int *a [[texture(0)]]) { }"},
        {"implicitly narrower", "kernel void k(device int *a [[buffer(0)]]) { a[0] = 3.5; a[1] = b; }"},
    };
    for (size_t i = 0; i < sizeof sources / sizeof *sources; i++)
        library(sources[i][0], @(sources[i][1]), nil);
    /* All of it, with the lines it shows. */
    NSError *error = nil;
    [dev newLibraryWithSource:@"kernel void k(device int *a [[buffer(0)]]) {\n    a[0] = nothing + 1;\n}" options:nil error:&error];
    printf("[%s]\n", error.localizedDescription.UTF8String);
}

static void
later(void)
{
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [dev newLibraryWithSource:@"kernel void k() { }" options:nil completionHandler:^(id<MTLLibrary> l, NSError *e) {
      printf("later: %s %d\n", [l.functionNames componentsJoinedByString:@" "].UTF8String, e != nil);
      dispatch_semaphore_signal(done);
    }];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    [dev newLibraryWithSource:@"kernel void k() { x; }" options:nil completionHandler:^(id<MTLLibrary> l, NSError *e) {
      printf("later: %d %ld\n", l != nil, (long)e.code);
      dispatch_semaphore_signal(done);
    }];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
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
        pair(), options(), constants(), names(), errors(), later();
    }
    return 0;
}
