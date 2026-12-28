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

/* Runs a kernel over a SIMD group and shows the first words it leaves. */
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
    [e dispatchThreads:MTLSizeMake(32, 1, 1) threadsPerThreadgroup:MTLSizeMake(32, 1, 1)];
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
{"interpolants by template", "#include <metal_stdlib>\nusing namespace metal;\nstruct V { float4 at [[position]]; interpolant<float2, interpolation::perspective> a; interpolant<float, interpolation::no_perspective> b; };\ntemplate <typename T, typename P> T get(thread interpolant<T, P> &i) { return i.interpolate_at_center(); }\nfragment float4 f(V v [[stage_in]]) { interpolation::perspective p; (void)p; return float4(get(v.a), get(v.b), 1); }"},
        {"outputs by constant", "#include <metal_stdlib>\nusing namespace metal;\nconstant bool a [[function_constant(0)]]; constant bool b = !a;\nstruct O { float4 x [[color(0), function_constant(a)]]; float4 y [[color(0), function_constant(b)]]; float z [[depth(any), function_constant(b)]]; };\nfragment O f() { O o; if (a) o.x = 1; else o.y = 2, o.z = 0.5; return o; }"},
        {"a group below 0", "#include <metal_stdlib>\nusing namespace metal;\nfragment void f(device uint *b [[buffer(0), raster_order_group(-1)]]) { b[0] = 1; }"},
        {"a group for constants", "#include <metal_stdlib>\nusing namespace metal;\nfragment void f(constant uint *b [[buffer(0), raster_order_group(1)]]) { }"},
        {"a sampler's group", "#include <metal_stdlib>\nusing namespace metal;\nfragment float4 f(sampler b [[sampler(0), raster_order_group(1)]]) { return 1; }"},
        {"a kernel's group", "#include <metal_stdlib>\nusing namespace metal;\nkernel void f(device uint *b [[buffer(0), raster_order_group(1)]]) { b[0] = 1; }"},
        {"a vertex's group", "#include <metal_stdlib>\nusing namespace metal;\nvertex void f(device uint *b [[buffer(0), raster_order_group(1)]]) { b[0] = 1; }"},
        {"a position's group", "#include <metal_stdlib>\nusing namespace metal;\nfragment float4 f(float4 b [[position, raster_order_group(1)]]) { return b; }"},
        {"groups", "#include <metal_stdlib>\nusing namespace metal;\nstruct A { device uint *p [[raster_order_group(3)]]; };\nstruct O { float4 a [[color(0), raster_order_group(9)]]; };\nfragment O f(constant A &s, device uint *b [[raster_order_group(2)]], array<texture2d<float, access::write>, 3> t [[texture(0), raster_order_group(2)]]) { *s.p = 1; return {1}; }"},
        {"resources in a structure", "#include <metal_stdlib>\nusing namespace metal;\nstruct P { device uint *b [[buffer(3)]]; texture2d<float> t; sampler s; constant float4 &c; };\nkernel void f(P p, device int *z, uint i [[thread_position_in_grid]]) { p.b[i] = p.t.sample(p.s, p.c.xy, level(0)).x + z[0]; }"},
        {"a structure of values", "#include <metal_stdlib>\nusing namespace metal;\nstruct P { uint i; float4 c; };\nkernel void f(P p) { }"},
        {"a structure of some", "#include <metal_stdlib>\nusing namespace metal;\nstruct P { float4 at; float4 c [[color(0)]]; };\nfragment float4 f(P p) { return p.at + p.c; }"},
        {"a structure of both", "#include <metal_stdlib>\nusing namespace metal;\nstruct P { device uint *b [[buffer(0)]]; float4 c [[color(1)]]; };\nfragment float4 f(P p) { return p.c; }"},
        {"a vertex's colors", "#include <metal_stdlib>\nusing namespace metal;\nstruct P { float4 c [[color(0)]]; };\nvertex float4 f(P p) { return p.c; }"},
        {"a structure twice", "#include <metal_stdlib>\nusing namespace metal;\nstruct P { device uint *b [[buffer(0)]]; };\nkernel void f(P p, P q) { }"},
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

/* More of the language: each in a kernel of its own, so that one that fails doesn't take others along. */
static void
language(void)
{
    static const struct { const char *name, *before, *arguments, *body; } parts[] = {
        {"threadgroup variables with values", "", "", "threadgroup uint t = 7; out[i] = t + i;"},
        {"vectors that count", "", "", "uint3 v = uint3(i, 5, 9); v++; uint3 w = v--; out[i] = v.x + w.y * 16 + (++v).z * 256;"},
        {"vectors of vectors", "", "", "uint2 a = uint2(i, 3); uint4 v = uint4(a, a.yx); out[i] = v.x + v.y * 16 + v.z * 256 + v.w * 4096;"},
        {"types", "constant int fixed[4] = {1, 2, 3, 4};\ntemplate <typename T> uint is_plain(constant T &) { return is_same_v<T, int>; }\n", "",
         "out[i] = is_plain(fixed[0]) + 2 * is_integral_v<uint3> + 4 * is_floating_point_v<half2> + 8 * is_scalar_v<float4> + 16 * is_same_v<constant int, const constant int>;"},
        {"limits", "", "", "out[i] = as_type<uint>(numeric_limits<float>::max()) + uint(numeric_limits<short>::min()) + i;"},
        {"a struct that points to itself", "struct Node { device Node *next; uint value; };\n", "device Node *list [[buffer(1)]], ", "out[i] = i + sizeof(Node);"},
        {"array references", "uint total(array_ref<uint> a) { uint n = 0; for (uint i = 0; i < a.size(); i++) n += a[i]; return n; }\n", "", "array<uint, 4> a = {{i, 1, 2, 3}}; out[i] = total(a);"},
        {"coherent memory", "", "", "device coherent(device) uint *o = out; o[i] = i * 3; atomic_thread_fence(mem_flags::mem_device, memory_order_seq_cst, thread_scope_device);"},
        {"matrices of a SIMD group", "", "", "threadgroup float t[80]; for (uint k = i; k < 80; k += 8) t[k] = k % 11;\nthreadgroup_barrier(mem_flags::mem_threadgroup);\n"
         "simdgroup_float8x8 a, b, c = simdgroup_float8x8(2.0f), d; simdgroup_load(a, t); simdgroup_load(b, t, 9, ulong2(1, 0)); simdgroup_load(d, t, 8, ulong2(0, 1), true);\n"
         "simdgroup_multiply_accumulate(c, a, b, c); simdgroup_multiply(c, c, d);\nsimdgroup_barrier(mem_flags::mem_threadgroup); simdgroup_store(c, t); threadgroup_barrier(mem_flags::mem_threadgroup); out[i] = uint(t[i * 9]);"},
        {"a SIMD group's elements", "", "", "threadgroup half t[64]; for (uint k = i; k < 64; k += 32) t[k] = k;\nthreadgroup_barrier(mem_flags::mem_threadgroup);\n"
         "simdgroup_half8x8 a, d(3.0h); simdgroup_load(a, t); a.thread_elements()[1] += 100; out[i] = uint(a.thread_elements()[0]) + uint(a.thread_elements()[1]) * 256 + uint(d.thread_elements()[0]) * 65536;"},
        {"matrices of other numbers", "", "", "threadgroup float t[64]; threadgroup half h[64]; for (uint k = i; k < 64; k += 32) t[k] = k % 7, h[k] = k % 5;\nthreadgroup_barrier(mem_flags::mem_threadgroup);\n"
         "simdgroup_float8x8 a, c; simdgroup_half8x8 b, d; simdgroup_load(a, t); simdgroup_load(b, h); simdgroup_multiply(c, a, b); simdgroup_multiply_accumulate(d, b, a, b);\n"
         "out[i] = uint(c.thread_elements()[1]) + uint(d.thread_elements()[0]) * 65536;"},
        {"constants without values", "constant float3x3 none = {};\nconstexpr float3 set() { float3 v = float3(0); v[0] = 4; v.y = 5; v[2] = 6; return v; }\nconstant float3 some = set();\n", "",
         "out[i] = uint(none[1][1]) + uint(some[i % 3]) + uint(transpose(float2x2(1, 2, 3, 4))[0][1]) * 16;"},
        {"constants worked out", "constant float turn = 2.5f + float3x3(2.0f)[1][1];\nconstant uint2 twice = uint2(turn * 100, 3) * 2;\n", "", "out[i] = twice[i % 2];"},
        {"a length of a packed vector", "template <typename T, uint N> uint length_of(packed_vec<T, N>) { return N; }\n", "", "out[i] = length_of(packed_float3(1.0f)) + length_of(packed_half2(1.0h));"},
        {"views of arrays", "", "", "const array<uint, 3> a = {{4, 5, i}}; const uint b[2] = {7, 8}; out[i] = make_array_ref(a)[2] + make_array_ref(b)[1] + make_array_ref(b).size();"},
        {"matrix products", "", "", "float3x3 m = float3x3(2.0f); m[0][1] = i; float3 v = float3(1, 2, 3); v *= m; out[i] = uint(v.x) + uint(v.y) * 256 + uint(v.z) * 65536;"},
        {"matrices behind pointers", "struct Both { const device float2x3 *from; device float2x3 *to; };\n", "", "Both b = {(const device float2x3 *)(out + 32), (device float2x3 *)out}; if (i == 0) (*b.to) = (*b.from);"},
        {"strings", "", "", "const constant char *a = \"abcdefgh\"; out[i] = a[i] + sizeof(\"xyz\");"},
        {"a string elsewhere", "", "", "const thread char *a = \"abc\"; out[i] = a[i];"},
        {"casts of vectors", "", "", "float2 f = float2(i + 0.5f, 300.7f); uint2 a = static_cast<uint2>(f); uchar2 b = (uchar2)a; half2 c = static_cast<half2>(a); bool2 d = static_cast<bool2>(f);\n"
         "uint2 e = static_cast<uint2>(packed_float2(f)), g = uint2(packed_float2(f)); out[i] = a.x + b.y + uint(c.x) * 256 + d.x * 65536 + (e.x + g.x) * 131072;"},
        {"vectors in templates", "template <typename T> uint g(T t) { uint2 a(t, 3); uint3 b(uint2(t), t); uint4 c = uint4(a, b.xy); uint2 d = {t, t}; return a.y + b.z + c.w + d.x; }\n", "", "out[i] = g(i); assert(i > 100);"},
        {"lambdas", "", "", "auto twice = [&](uint x) { return x * 2 + i; }; out[i] = twice(5);"},
        {"derived structs", "struct A { uint x; }; struct B : A { uint y; };\n", "", "B b; b.x = i; b.y = 2; out[i] = b.x + b.y;"},
        {"logs", "", "", "out[i] = i; os_log_default.log(\"%u %f %v4hli\", i, 1.0f, int4(1)); os_log_default.log_error(\"none\");"},
        {"wrong logs", "", "", "os_log_default.log(\"%d\", 1.0f);\nos_log_default.log(\"%d\");\nos_log_default.log(\"%d\", 1, 2);\nos_log_default.log(\"%s\", 1);"},
        {"any arguments", "struct A { void p(int a, ...) {} };\ntemplate <typename... T> uint count(T... all) { return sizeof...(all); }\n", "", "out[i] = count(1, 2, i);"},
        {"unknown words", "", "", "goto end; end: out[i] = 1;"},
    };
    for (size_t i = 0; i < sizeof parts / sizeof *parts; i++)
        work(parts[i].name, @"k", [NSString stringWithFormat:@"#include <metal_stdlib>\nusing namespace metal;\n%skernel void k(device uint *out [[buffer(0)]], %suint i [[thread_position_in_grid]]) {\n%s\n}\n",
                                                             parts[i].before, parts[i].arguments, parts[i].body], nil, nil);
}

/* Fragments that ask for values where they want them, compare and exchange on textures, and samples. */
static void
fragments(NSUInteger samples)
{
    id<MTLLibrary> l = library("fragments",
                               @"#include <metal_stdlib>\nusing namespace metal;\n"
                                "struct Out { float4 at [[position]]; float2 a; float3 b; };\n"
                                "struct In { interpolant<float2, interpolation::perspective> a; interpolant<float3, interpolation::no_perspective> b; float4 at [[position]]; };\n"
                                "vertex Out corner(uint i [[vertex_id]]) {\n"
                                "    float2 p = float2(i == 1 ? 3 : -1, i == 2 ? 3 : -1);\n    float w = 1 + i;\n    return {float4(p, 0, 1) * w, float2(i, p.x), float3(p, i * i)};\n}\n"
                                "fragment float4 fill(In in [[stage_in]], device int *out [[buffer(0)]], texture2d<uint, access::read_write> t [[texture(0)]]) {\n"
                                "    device int *o = out + (uint(in.at.y) * 8 + uint(in.at.x)) * 8;\n"
                                "    float2 a = in.a.interpolate_at_center(), s = in.a.interpolate_at_sample(get_num_samples() - 1), off = in.a.interpolate_at_offset(float2(0.25, 0.875));\n"
                                "    float3 b = in.b.interpolate_at_centroid(), bs = in.b.interpolate_at_sample(0);\n"
                                "    o[0] = rint(a.x * 1024), o[1] = rint(a.y * 1024), o[2] = rint(s.x * 1024), o[3] = rint(off.y * 1024), o[4] = rint(b.z * 1024), o[5] = rint(bs.x * 1024);\n"
                                "    o[6] = get_num_samples(); float2 where = get_sample_position(get_num_samples() - 1); o[7] = where.x * 256 + where.y * 65536;\n"
                                "    uint4 expected = uint4(uint(in.at.x) & 1); bool done;\n"
                                "    do done = t.atomic_compare_exchange_weak(uint2(in.at.xy), &expected, uint4(9 + uint(in.at.x)));\n"
                                "    while (!done && expected.x == (uint(in.at.x) & 1));\n"
                                "    return float4(done, expected.x, 0, 1);\n}\n",
                               nil);
    if (!l)
        return;
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [l newFunctionWithName:@"corner"], d.fragmentFunction = [l newFunctionWithName:@"fill"];
    d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm, d.rasterSampleCount = samples;
    NSError *error = nil;
    id<MTLRenderPipelineState> state = [dev newRenderPipelineStateWithDescriptor:d error:&error];
    if (!state) {
        printf("no pipeline: %s\n", error.localizedDescription.UTF8String);
        return;
    }
    MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR32Uint width:8 height:8 mipmapped:NO];
    t.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite | MTLTextureUsageShaderAtomic, t.storageMode = MTLStorageModeShared;
    id<MTLTexture> words = [dev newTextureWithDescriptor:t];
    uint32_t zero[64] = {0}, p[64];
    [words replaceRegion:MTLRegionMake2D(0, 0, 8, 8) mipmapLevel:0 withBytes:zero bytesPerRow:32];
    t.pixelFormat = MTLPixelFormatRGBA8Unorm, t.usage = MTLTextureUsageRenderTarget;
    id<MTLTexture> image = [dev newTextureWithDescriptor:t];
    t.storageMode = MTLStorageModePrivate;
    if (samples > 1)
        t.textureType = MTLTextureType2DMultisample, t.sampleCount = samples;
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor new];
    pass.colorAttachments[0].texture = samples > 1 ? [dev newTextureWithDescriptor:t] : image, pass.colorAttachments[0].resolveTexture = samples > 1 ? image : nil;
    pass.colorAttachments[0].loadAction = MTLLoadActionClear, pass.colorAttachments[0].storeAction = samples > 1 ? MTLStoreActionMultisampleResolve : MTLStoreActionStore;
    id<MTLBuffer> out = [dev newBufferWithLength:64 * 32 options:0];
    id<MTLCommandBuffer> c = [queue commandBuffer];
    id<MTLRenderCommandEncoder> e = [c renderCommandEncoderWithDescriptor:pass];
    [e setRenderPipelineState:state], [e setFragmentBuffer:out offset:0 atIndex:0], [e setFragmentTexture:words atIndex:0];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [e endEncoding], [c commit], [c waitUntilCompleted];
    printf(" status %ld\n", (long)c.status);
    for (int i = 0; i < 64; i += 9, puts(""))
        for (int k = 0; k < 8; k++)
            printf(" %d", ((const int *)out.contents)[i * 8 + k]);
    [words getBytes:p bytesPerRow:32 fromRegion:MTLRegionMake2D(0, 0, 8, 8) mipmapLevel:0];
    for (int i = 0; i < 8; i++) printf(" %u", p[24 + i]);
    puts("");
    if (samples > 1)
        return;                                              /* (with more, this Mac's GPU does an atomic once for each sample) */
    [image getBytes:p bytesPerRow:32 fromRegion:MTLRegionMake2D(0, 0, 8, 8) mipmapLevel:0];
    for (int i = 0; i < 8; i++) printf(" %08x", p[24 + i]);
    puts("");
}

static NSString *const good = @"kernel void k(device uint *out [[buffer(0)]], uint i [[thread_position_in_grid]]) { out[i] = i; }\n";
/* What the compiler goes too deep into, and dies of. */
static NSString *
endlesslyDeep(void)
{
    return [NSString stringWithFormat:@"kernel void k(device int *o) { o[0] = %@1; }", [@"" stringByPaddingToLength:400000 withString:@"-" startingAtIndex:0]];
}

/* Whoever asks while the compiler is dying, or was in it when another's program ended it, still gets an answer: only
   the programs at fault are refused. */
static void
crashes(void)
{
    NSString *deep = endlesslyDeep();
    __block _Atomic int well = 0, badly = 0;
    dispatch_apply(24, DISPATCH_APPLY_AUTO, ^(size_t i) {
        if ([dev newLibraryWithSource:i % 12 ? good : deep options:nil error:NULL]) well++;
        else badly++;
    });
    printf("2 too deep among 24 at once: %d not compiled, %d compiled\n", badly, well);
}

/* What must not take the app, or the whole system, along: programs that end the compiler, keep it busy or fill its memory,
   and shaders that never end. Only Finch's software device gets these ("limits"): a real GPU would stop drawing the screen. */
static void
limits(void)
{
    /* No family but those whose every feature is there: tessellation and indirect command buffers aren't. */
    static const int families[] = {1001, 1002, 1003, 1004, 1005, 1006, 1007, 1008, 1009, 1010, 2001, 2002, 3001, 3002, 3003, 4001, 4002, 5001, 5002};
    printf("families:");
    for (unsigned i = 0; i < sizeof families / sizeof *families; i++)
        if ([dev supportsFamily:(MTLGPUFamily)families[i]]) printf(" %d", families[i]);
    printf("\nmissing: raster order groups %d, sample positions %d, amplification %d, counters %d, rate maps %d, dynamic libraries %d %d, ray tracing %d %d, function pointers %d %d, sparse %d\n",
           !dev.areRasterOrderGroupsSupported, !dev.areProgrammableSamplePositionsSupported, ![dev supportsVertexAmplificationCount:2], ![dev supportsCounterSampling:MTLCounterSamplingPointAtStageBoundary],
           ![dev supportsRasterizationRateMapWithLayerCount:1], !dev.supportsDynamicLibraries, !dev.supportsRenderDynamicLibraries, !dev.supportsRaytracing, !dev.supportsRaytracingFromRender,
           !dev.supportsFunctionPointers, !dev.supportsFunctionPointersFromRender, !dev.sparseTileSizeInBytes);
    if (![dev.name isEqual:@"Finch Software Renderer"]) {
        puts("only for Finch's software device");
        return;
    }
    work("too deep", @"k", endlesslyDeep(), nil, nil);
    work("after it", @"k", good, nil, nil);
    crashes();
    NSMutableString *large = [NSMutableString stringWithString:@"#define A0 +1+1+1+1\n"];
    for (int i = 1; i < 40; i++)
        [large appendFormat:@"#define A%d A%d A%d\n", i, i - 1, i - 1];
    [large appendString:@"kernel void k(device int *o) { o[0] = 0 A39; }"];
    NSError *error = nil;
    [dev newLibraryWithSource:large options:nil error:&error];
    printf("too large: %s\n", error.localizedDescription.UTF8String);
    work("after it", @"k", good, nil, nil);

    static const char *const endless[] = {"for (uint k = i; out[k & 7] != 12345; k++) out[k & 7] = k & 1023;",
                                          "for (uint k = i; out[k & 7] != 12345; k++) { out[k & 7] = k & 1023; threadgroup_barrier(mem_flags::mem_device); }"};
    id<MTLBuffer> out = [dev newBufferWithLength:256 options:0];
    for (int i = 0; i < 3; i++) {
        id<MTLLibrary> l = library(i < 2 ? "endless" : "after it", i == 2 ? good : [NSString stringWithFormat:@"#include <metal_stdlib>\nusing namespace metal;\n"
                                                           "kernel void k(device volatile uint *out [[buffer(0)]], uint i [[thread_position_in_grid]]) { %s }\n", endless[i]], nil);
        id<MTLComputePipelineState> state = [dev newComputePipelineStateWithFunction:[l newFunctionWithName:@"k"] error:&error];
        id<MTLCommandBuffer> c = [queue commandBuffer];
        id<MTLComputeCommandEncoder> e = [c computeCommandEncoder];
        [e setComputePipelineState:state], [e setBuffer:out offset:0 atIndex:0];
        [e dispatchThreads:MTLSizeMake(4096, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
        [e endEncoding], [c commit], [c waitUntilCompleted];
        printf("  status %ld, %s %ld %s\n", (long)c.status, c.error.domain.UTF8String, (long)c.error.code, c.error.localizedDescription.UTF8String);
    }
}

/* What a pipeline refuses of its functions, by what they declare, and what it lets pass. */
static void
pipelines(void)
{
    id<MTLLibrary> l = library("pipelines", @"#include <metal_stdlib>\nusing namespace metal;\n"
        "struct V { float4 a [[attribute(0)]]; float b [[attribute(1)]]; };\n"
        "struct O { float4 p [[position]]; float x [[user(x)]]; };\n"
        "vertex O both(V v [[stage_in]]) { return {v.a + v.b, 1}; }\n"
        "vertex O one(V v [[stage_in]]) { return {v.a, 1}; }\n"
        "struct F { float x [[user(x)]]; float y [[user(y)]]; };\n"
        "fragment float4 usesone(F f [[stage_in]]) { return f.x; }\n"
        "fragment float4 usesboth(F f [[stage_in]]) { return f.x + f.y; }\n"
        "struct C { float4 c [[color(1)]]; };\n"
        "fragment float4 reads(C c [[stage_in]]) { return c.c; }\n"
        "fragment float4 couldread(C c [[stage_in]]) { return 1; }\n"
        "struct Two { float4 a [[color(0)]]; float4 b [[color(1)]]; };\n"
        "fragment Two two() { return {1, 1}; }\n"
        "fragment void nothing() {}\n"
        "fragment uint uint1() { return 1; }\nfragment float float1() { return 1; }\nfragment half2 half_2() { return 1; }\n"
        "fragment float3 float_3() { return 1; }\nfragment half4 half_4() { return 1; }\n"
        "fragment int4 int_4() { return 1; }\nfragment ushort4 ushort_4() { return 1; }\n", nil);
    static const char *const vertices[] = {"both", "one"};
    static const char *const others[] = {"usesone", "usesboth", "reads", "couldread", "two", "nothing"};
    static const char *const answers[] = {"uint1", "float1", "half_2", "float_3", "half_4", "int_4", "ushort_4"};
    static const uint16_t some[] = {MTLPixelFormatRGBA8Unorm, MTLPixelFormatRGBA8Uint, MTLPixelFormatR8Unorm, MTLPixelFormatInvalid};
    static const uint16_t formats[] = {1, 10, 11, 12, 13, 14, 20, 22, 23, 24, 25, 30, 31, 32, 33, 34, 40, 41, 42, 43, 53, 54, 55, 60, 62, 63, 64, 65, 70, 71, 72,
                                       73, 74, 80, 81, 90, 91, 92, 93, 94, 103, 104, 105, 110, 112, 113, 114, 115, 123, 124, 125, 552, 553, 554, 555};
    void (^make)(NSString *, const char *, const char *, NSUInteger, int) = ^(NSString *what, const char *v, const char *f, NSUInteger format, int attributes) {
        MTLRenderPipelineDescriptor *d = [[MTLRenderPipelineDescriptor alloc] init];
        d.vertexFunction = [l newFunctionWithName:@(v)];
        d.fragmentFunction = f ? [l newFunctionWithName:@(f)] : nil;
        d.colorAttachments[0].pixelFormat = (MTLPixelFormat)format;
        if (!format)
            d.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
        MTLVertexDescriptor *of = [MTLVertexDescriptor vertexDescriptor];
        for (int i = 0; i < attributes; i++)
            of.attributes[i].format = i ? MTLVertexFormatFloat : MTLVertexFormatFloat4;
        of.layouts[0].stride = 16;
        d.vertexDescriptor = attributes >= 0 ? of : nil;
        NSError *error = nil;
        id<MTLRenderPipelineState> state = [dev newRenderPipelineStateWithDescriptor:d error:&error];
        printf("  %s: %s%s\n", what.UTF8String, state ? "made" : "", state ? "" : error.localizedDescription.UTF8String);
    };
    for (int i = 0; i < 2; i++)
        for (int n = -1; n < 3; n++)
            make([NSString stringWithFormat:@"%s, %d attributes", vertices[i], n], vertices[i], NULL, 80, n);
    for (size_t i = 0; i < 6; i++)
        for (size_t k = 0; k < 4; k++)
            make([NSString stringWithFormat:@"%s to %u", others[i], some[k]], "one", others[i], some[k], 2);
    for (size_t i = 0; i < 7; i++)
        for (size_t k = 0; k < sizeof formats / sizeof *formats; k++)
            make([NSString stringWithFormat:@"%s to %u", answers[i], formats[k]], "one", answers[i], formats[k], 2);
}

/* Kernels' attributes, and the region they are of. */
static void
attributes(void)
{
    id<MTLLibrary> l = library("attributes", @"#include <metal_stdlib>\nusing namespace metal;\n"
        "struct A { float4 a [[attribute(0)]]; float b [[attribute(1)]]; };\n"
        "kernel void region(device uint *o [[buffer(0)]], uint3 s [[grid_size]], uint3 g [[grid_origin]], uint3 p [[thread_position_in_grid]]) {\n"
        "    if (all(p == 0)) { o[0] = s.x; o[1] = s.y; o[2] = s.z; o[3] = g.x; o[4] = g.y; o[5] = g.z; }\n}\n"
        "kernel void both(A a [[stage_in]], device float *o [[buffer(0)]], uint2 i [[thread_position_in_grid]]) { o[i.x + 4 * i.y] = a.a.x + a.a.w * 1000 + a.b; }\n"
        "kernel void unused(A a [[stage_in]], device float *o [[buffer(0)]], uint2 i [[thread_position_in_grid]]) { o[i.x + 4 * i.y] = 1; }\n", nil);
    id<MTLBuffer> out = [dev newBufferWithLength:256 options:0], from = [dev newBufferWithLength:4096 options:0], order = [dev newBufferWithLength:64 options:0];
    for (int i = 0; i < 1024; i++)
        ((float *)from.contents)[i] = (float)i;
    for (int i = 0; i < 16; i++)
        ((uint16_t *)order.contents)[i] = (uint16_t)(i * 5 % 8);
    MTLSize group = MTLSizeMake(3, 2, 1);
    for (int groups = 0; groups < 2; groups++)
        for (int set = 0; set < 2; set++) {
            id<MTLComputePipelineState> state = [dev newComputePipelineStateWithFunction:[l newFunctionWithName:@"region"] error:NULL];
            id<MTLCommandBuffer> c = [queue commandBuffer];
            id<MTLComputeCommandEncoder> e = [c computeCommandEncoder];
            [e setComputePipelineState:state], [e setBuffer:out offset:0 atIndex:0];
            if (set)
                [e setStageInRegion:MTLRegionMake3D(3, 4, 5, 6, 7, 8)];
            if (groups)
                [e dispatchThreadgroups:MTLSizeMake(2, 2, 1) threadsPerThreadgroup:group];
            else
                [e dispatchThreads:MTLSizeMake(5, 3, 2) threadsPerThreadgroup:group];
            [e endEncoding], [c commit], [c waitUntilCompleted];
            const uint32_t *o = out.contents;
            printf("  %s, %s region: %u %u %u at %u %u %u\n", groups ? "threadgroups" : "threads", set ? "a" : "no", o[0], o[1], o[2], o[3], o[4], o[5]);
        }
    for (NSString *name in @[@"region", @"both", @"unused"]) {
        id<MTLFunction> f = [l newFunctionWithName:name];
        for (MTLAttribute *a in f.stageInputAttributes)
            printf("  %s has %s %lu %lu %d\n", name.UTF8String, a.name.UTF8String, (unsigned long)a.attributeIndex, (unsigned long)a.attributeType, a.active);
        NSError *error = nil;
        id<MTLComputePipelineState> state = [dev newComputePipelineStateWithFunction:f error:&error];
        printf("  %s without a descriptor: %s\n", name.UTF8String, state ? "made" : error.localizedDescription.UTF8String);
    }
    for (NSString *name in @[@"both", @"unused"])
        for (int step = 0; step < 7; step++) /* the last two lack one attribute, and both */
            for (int set = 0; set < 2; set++) {
                static const MTLStepFunction steps[] = {MTLStepFunctionConstant, MTLStepFunctionThreadPositionInGridX, MTLStepFunctionThreadPositionInGridY,
                                                        MTLStepFunctionThreadPositionInGridXIndexed, MTLStepFunctionThreadPositionInGridYIndexed, MTLStepFunctionThreadPositionInGridX, MTLStepFunctionThreadPositionInGridX};
                MTLComputePipelineDescriptor *d = [[MTLComputePipelineDescriptor alloc] init];
                MTLStageInputOutputDescriptor *in = [MTLStageInputOutputDescriptor stageInputOutputDescriptor];
                d.computeFunction = [l newFunctionWithName:name];
                if (step < 6)
                    in.attributes[0].format = MTLAttributeFormatFloat3, in.attributes[0].bufferIndex = 1;
                if (step < 5)
                    in.attributes[1].format = MTLAttributeFormatFloat, in.attributes[1].bufferIndex = 1, in.attributes[1].offset = 16;
                in.layouts[1].stride = 32, in.layouts[1].stepFunction = steps[step], in.layouts[1].stepRate = step ? 1 : 0;
                in.indexBufferIndex = 2, in.indexType = MTLIndexTypeUInt16;
                d.stageInputDescriptor = in;
                NSError *error = nil;
                id<MTLComputePipelineState> state = [dev newComputePipelineStateWithDescriptor:d options:0 reflection:nil error:&error];
                printf("  %s, step %d%s:", name.UTF8String, step, set ? ", a region" : "");
                if (!state) {
                    printf(" %s\n", error.localizedDescription.UTF8String);
                    continue;
                }
                memset(out.contents, 0, 256);
                id<MTLCommandBuffer> c = [queue commandBuffer];
                id<MTLComputeCommandEncoder> e = [c computeCommandEncoder];
                [e setComputePipelineState:state], [e setBuffer:out offset:0 atIndex:0], [e setBuffer:from offset:0 atIndex:1], [e setBuffer:order offset:0 atIndex:2];
                if (set)
                    [e setStageInRegion:MTLRegionMake2D(2, 1, 4, 4)];
                [e dispatchThreads:MTLSizeMake(4, 3, 1) threadsPerThreadgroup:group];
                [e endEncoding], [c commit], [c waitUntilCompleted];
                for (int i = 0; i < 12; i++)
                    printf(" %g", ((float *)out.contents)[i]);
                printf("\n");
            }
}

/* --- what reflection says of arrays<T, N> --- */

static void
members(int depth, MTLStructType *s)
{
    for (MTLStructMember *m in s.members) {
        MTLArrayType *a = m.arrayType;
        MTLPointerType *p = m.pointerType;
        printf("%*s%s: %lu at %lu", depth * 2, "", m.name.UTF8String, (unsigned long)m.dataType, m.offset);
        if (a) printf(", %lu of %lu by %lu", a.arrayLength, (unsigned long)a.elementType, a.stride);
        if (p) printf(", to %lu of %lu bytes", (unsigned long)p.elementType, p.dataSize);
        puts("");
        MTLStructType *in = m.structType ?: a.elementStructType ?: p.elementStructType;
        if (in) members(depth + 1, in);
    }
}
static void
arrays(void)
{
    puts("arrays, reflected");
    NSError *error = nil;
    id<MTLLibrary> l = [dev newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal;\n"
        "struct In { float2 a; array<half3, 2> h; };\n"
        "struct S { array<int4, 4> arr; array<array<array<int, 2>, 3>, 4> deep; array<In, 2> in; array<float, 3> c[2]; int last; };\n"
        "struct T { array<texture2d<float>, 3> t; array<float, 5> f; device array<uint, 2> *p; };\n"
        "kernel void k(constant S &s [[buffer(0)]], device array<float, 4> *b [[buffer(1)]], constant array<uint, 3> &u [[buffer(2)]], device array<In, 2> &v [[buffer(3)]],\n"
        "              constant T &t [[buffer(4)]], device array<atomic_uint, 2> *at [[buffer(5)]])\n"
        "{ b->data()[0] = s.arr[1].x + s.deep[1][2][0] + s.in[1].a.x + s.c[1][2] + u[1] + v[0].a.y + t.f[2] + t.p->data()[0] + t.t[1].read(uint2(0)).x;\n"
        "  atomic_fetch_add_explicit(&(*at)[1], 1, memory_order_relaxed); }\n" options:nil error:&error];
    MTLComputePipelineReflection *r = nil;
    [dev newComputePipelineStateWithFunction:[l newFunctionWithName:@"k"] options:MTLPipelineOptionBindingInfo | MTLPipelineOptionBufferTypeInfo reflection:&r error:&error];
    for (id<MTLBufferBinding> b in [r.bindings sortedArrayUsingComparator:^(id<MTLBinding> x, id<MTLBinding> y) { return [@(x.index) compare:@(y.index)]; }]) {
        printf(" %s: %lu of %lu bytes, access %lu\n", b.name.UTF8String, (unsigned long)b.bufferDataType, b.bufferDataSize, (unsigned long)b.access);
        members(1, b.bufferStructType);
    }
}

/* --- helper pixels: they take part in what a SIMD group or a quad does together --- */

static void
helpers(void)
{
    id<MTLLibrary> l = library("helpers",
                               @"#include <metal_stdlib>\nusing namespace metal;\n"
                                "vertex float4 whole(uint i [[vertex_id]]) { return float4(float2(i & 1, i >> 1) * 4 - 1, 0, 1); }\n"
                                "fragment void see(float4 at [[position]], device int *out [[buffer(0)]], constant bool &drops [[buffer(1)]]) {\n"
                                "    if (drops && uint(at.x) % 2 == 0) discard_fragment();\n"
                                "    int x = at.x, v[12] = {simd_sum(x + 1), simd_max(int(at.y)), simd_prefix_exclusive_sum(1), quad_sum(x + 1), quad_min(x), quad_prefix_inclusive_sum(1),\n"
                                "        simd_broadcast_first(x), quad_broadcast(x, 1), quad_shuffle(x, 2), simd_all(!simd_is_helper_thread()), simd_any(simd_is_helper_thread()),\n"
                                "        int(popcount(uint(ulong(simd_active_threads_mask()))))};\n"
                                "    device int *o = out + ((uint(at.y) & 1) * 2 + (uint(at.x) & 1)) * 12;\n"
                                "    for (int i = 0; i < 12; i++) o[i] = v[i];\n}\n",
                               nil);
    if (!l) return;
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [l newFunctionWithName:@"whole"], d.fragmentFunction = [l newFunctionWithName:@"see"];
    d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
    NSError *error = nil;
    id<MTLRenderPipelineState> state = [dev newRenderPipelineStateWithDescriptor:d error:&error];
    if (!state) {
        printf("no pipeline: %s\n", error.localizedDescription.UTF8String);
        return;
    }
    MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:8 height:8 mipmapped:NO];
    t.usage = MTLTextureUsageRenderTarget;
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor new];
    pass.colorAttachments[0].texture = [dev newTextureWithDescriptor:t], pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    static const MTLScissorRect boxes[] = {{3, 2, 1, 1}, {2, 3, 2, 1}, {2, 2, 2, 2}};
    for (int i = 0; i < 6; i++) {
        bool drops = i >= 3;
        id<MTLBuffer> out = [dev newBufferWithLength:48 * 4 options:0];
        id<MTLCommandBuffer> c = [queue commandBuffer];
        id<MTLRenderCommandEncoder> e = [c renderCommandEncoderWithDescriptor:pass];
        [e setRenderPipelineState:state], [e setFragmentBuffer:out offset:0 atIndex:0], [e setFragmentBytes:&drops length:1 atIndex:1], [e setScissorRect:boxes[i % 3]];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [e endEncoding], [c commit], [c waitUntilCompleted];
        for (int k = 0; k < 48; k++) printf("%s%d", k % 12 ? " " : " | ", ((const int *)out.contents)[k]);
        printf(" status %ld\n", (long)c.status);
    }
}

// What Metal's text leaves open or says in passing, and programs come to rely on.
static void
edges(void)
{
    id<MTLLibrary> l = library("edges",
                               @"#include <metal_stdlib>\nusing namespace metal;\n"
                                "kernel void divide(device int *o [[buffer(0)]], constant int *v [[buffer(1)]], uint i [[thread_position_in_grid]]) {\n"
                                "    int x = v[i % 8], y = v[i / 8]; uint ux = x, uy = y; device int *r = o + i * 12;\n"
                                "    r[0] = x / y, r[1] = x % y, r[2] = ux / uy, r[3] = ux % uy, r[4] = short(x) / short(y), r[5] = short(x) % short(y);\n"
                                "    r[6] = ushort(x) / ushort(y), r[7] = ushort(x) % ushort(y), r[8] = char(x) / char(y), r[9] = int(long(x) / long(y));\n"
                                "    r[10] = int(ulong(ux) % ulong(uy)), r[11] = (int4(x) / int4(y, 1, y, 2)).z;\n}\n"
                                "kernel void between(device float3x3 &m [[buffer(0)]], constant float3x3 &a [[buffer(1)]], device half3x3 &h [[buffer(2)]], device float2x3 &t [[buffer(3)]]) {\n"
                                "    m = (a * 2.0f + a) / -3.0f - a, h = half3x3(half3(a[0]), half3(a[1]), half3(a[2])), t = float2x3(a[0], a[1]), t[1] = a[2];\n}\n"
                                "kernel void compared(device float *o [[buffer(0)]], constant int4 *v [[buffer(1)]]) {\n"
                                "    o[0] = (v[0] > v[1]).y, o[1] = half((v[0] < v[1]).x), o[2] = (v[0] == v[1]).w ? 1 : 0, o[3] = (v[0].xyz >= v[1].xyz).z, o[4] = (v[0] > v[1]).x;\n}\n"
                                "kernel void far(device float4 *o [[buffer(0)]], constant float *v [[buffer(1)]], texture2d<float> t [[texture(0)]], array<sampler, 4> s [[sampler(0)]],\n"
                                "    uint i [[thread_position_in_grid]]) { for (int k = 0; k < 4; k++) o[i * 8 + k] = t.sample(s[k], float2(v[i], 0.3)), o[i * 8 + k + 4] = t.sample(s[k], float2(0.3, v[i])); }\n"
                                "kernel void compares(device float4 *o [[buffer(0)]], depth2d<float> t [[texture(0)]], sampler s [[sampler(0)]], uint i [[thread_position_in_grid]]) {\n"
                                "    float2 p = float2((i + 0.5) / 16, 0.35); o[i * 2] = t.sample_compare(s, p, 0.4), o[i * 2 + 1] = t.gather_compare(s, p, 0.4); }\n"
                                "kernel void halves(device half4 *o [[buffer(0)]], texture2d<half> t [[texture(0)]], sampler s [[sampler(1)]], uint i [[thread_position_in_grid]]) {\n"
                                "    float2 p = float2((i + 0.5) / 16, 0.03125); o[i * 2] = t.sample(s, p), o[i * 2 + 1] = t.read(uint2(i, 0)); }\n"
                                "kernel void sums(device uint *o [[buffer(0)]], uint i [[thread_position_in_grid]]) {\n"
                                "    o[i * 4] = as_type<ushort>(simd_prefix_exclusive_sum(1.0h)), o[i * 4 + 1] = as_type<uint>(simd_sum(-0.0f)), o[i * 4 + 2] = as_type<uint>(quad_prefix_exclusive_sum(1.0f));\n"
                                "    o[i * 4 + 3] = simd_prefix_exclusive_sum(1); }\n"
                                "kernel void untouched(device array<uint, 8> *a [[buffer(0)]], const device array<float2, 3> *b [[buffer(1)]]) {}\n"
                                "vertex float4 whole(uint i [[vertex_id]]) { return float4(float2(i & 1, i >> 1) * 4 - 1, 0, 1); }\n"
                                "fragment float4 lanes(uint a [[thread_index_in_simdgroup]], uint b [[threads_per_simdgroup]], uint c [[thread_index_in_quadgroup]]) { return float4(a % 4, b, c, 1); }\n",
                               nil);
    if (!l) return;
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA32Float width:16 height:16 mipmapped:NO];
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
    id<MTLTexture> t = [dev newTextureWithDescriptor:d];
    float texels[16 * 16 * 4];
    for (int i = 0; i < 16 * 16 * 4; i++) texels[i] = (i * 7919 % 1000) / 1000.f + 1e-5f * (i % 7);
    [t replaceRegion:MTLRegionMake2D(0, 0, 16, 16) mipmapLevel:0 withBytes:texels bytesPerRow:256];
    id<MTLSamplerState> samplers[4];
    for (int i = 0; i < 4; i++) {
        MTLSamplerDescriptor *s = [MTLSamplerDescriptor new];
        s.sAddressMode = s.tAddressMode = i < 2 ? MTLSamplerAddressModeClampToEdge : i == 2 ? MTLSamplerAddressModeRepeat : MTLSamplerAddressModeMirrorRepeat;
        s.minFilter = s.magFilter = i ? MTLSamplerMinMagFilterLinear : MTLSamplerMinMagFilterNearest, s.compareFunction = MTLCompareFunctionLessEqual;
        samplers[i] = [dev newSamplerStateWithDescriptor:s];
    }
    static const int numbers[8] = {7, -7, 0, 1, -1, INT_MIN, 100000, 3}, pairs[8] = {1, 9, 3, 4, 2, 4, 3, 4};
    static const float columns[12] = {1, 2, 3, 0, 4, 5, 6, 0, 7, 8, 9, 0}, places[8] = {NAN, INFINITY, -INFINITY, 1e9, -1e9, 3e4, 1e20, -3.3e3};
    static const struct { const char *name; const void *in; int bytes, threads, words, each; char as; } runs[] = {
        {"divide", numbers, 32, 64, 768, 12, 'd'}, {"between", columns, 48, 1, 12, 4, 'x'}, {"compared", pairs, 32, 1, 5, 5, 'f'}, {"far", places, 32, 8, 256, 32, 'f'},
        {"compares", NULL, 0, 8, 64, 8, 'f'}, {"halves", NULL, 0, 16, 64, 8, 'x'}, {"sums", NULL, 0, 4, 16, 4, 'x'}};
    for (size_t k = 0; k < sizeof runs / sizeof *runs; k++) {
        NSError *error = nil;
        id<MTLComputePipelineState> state = [dev newComputePipelineStateWithFunction:[l newFunctionWithName:@(runs[k].name)] error:&error];
        if (!state) {
            printf("%s: %s\n", runs[k].name, error.localizedDescription.UTF8String);
            continue;
        }
        id<MTLBuffer> out = [dev newBufferWithLength:4096 options:0], more = [dev newBufferWithLength:256 options:0];
        memset(out.contents, 0x77, 4096), memset(more.contents, 0x77, 256);
        id<MTLCommandBuffer> c = [queue commandBuffer];
        id<MTLComputeCommandEncoder> e = [c computeCommandEncoder];
        [e setComputePipelineState:state], [e setBuffer:out offset:0 atIndex:0], [e setBuffer:more offset:0 atIndex:2], [e setBuffer:more offset:128 atIndex:3], [e setTexture:t atIndex:0];
        [e setSamplerStates:samplers withRange:NSMakeRange(0, 4)];
        if (runs[k].in) [e setBytes:runs[k].in length:runs[k].bytes atIndex:1];
        [e dispatchThreads:MTLSizeMake(runs[k].threads, 1, 1) threadsPerThreadgroup:MTLSizeMake(MIN(runs[k].threads, 32), 1, 1)];
        [e endEncoding], [c commit], [c waitUntilCompleted];
        printf("%s, status %ld", runs[k].name, (long)c.status);
        for (int i = 0; i < runs[k].words; i++) {
            printf("%s", i % runs[k].each ? " " : "\n  ");
            if (runs[k].as == 'd') printf("%d", ((const int *)out.contents)[i]);
            else if (runs[k].as == 'x') printf("%08x", ((const unsigned *)out.contents)[i]);
            else printf("%.3f", ((const float *)out.contents)[i]);
        }
        if (k == 1) for (int i = 0; i < 64; i++) printf("%s%08x", i % 8 ? " " : "\n  ", ((const unsigned *)more.contents)[i]);
        printf("\n");
    }
    MTLComputePipelineReflection *r = nil;
    [dev newComputePipelineStateWithFunction:[l newFunctionWithName:@"untouched"] options:MTLPipelineOptionBindingInfo | MTLPipelineOptionBufferTypeInfo reflection:&r error:nil];
    for (id<MTLBufferBinding> b in r.bindings) printf("%s: %lu bytes, aligned to %lu, used %d\n", b.name.UTF8String, b.bufferDataSize, b.bufferAlignment, b.used);
    MTLRenderPipelineDescriptor *p = [MTLRenderPipelineDescriptor new];
    p.vertexFunction = [l newFunctionWithName:@"whole"], p.fragmentFunction = [l newFunctionWithName:@"lanes"], p.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA32Float;
    id<MTLRenderPipelineState> state = [dev newRenderPipelineStateWithDescriptor:p error:nil];
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor new];
    pass.colorAttachments[0].texture = t, pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    id<MTLCommandBuffer> c = [queue commandBuffer];
    id<MTLRenderCommandEncoder> e = [c renderCommandEncoderWithDescriptor:pass];
    if (state) [e setRenderPipelineState:state], [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [e endEncoding], [c commit], [c waitUntilCompleted];
    [t getBytes:texels bytesPerRow:256 fromRegion:MTLRegionMake2D(0, 0, 16, 16) mipmapLevel:0];
    printf("lanes");
    for (int i = 0; i < 32; i++) printf("%s(%g %g %g)", i % 8 ? " " : "\n  ", texels[i * 4], texels[i * 4 + 1], texels[i * 4 + 2]);
    printf("\n");
}

// The buffers that attributes come from, among a pipeline's bindings.
static void
bound(const char *what, NSArray *bindings)
{
    printf("%s\n", what);
    for (id<MTLBufferBinding> b in bindings) {
        MTLPointerType *p = b.bufferPointerType;
        printf("  %s: type %ld at %lu, used %d, argument %d, access %lu, %lu bytes of %lu, aligned to %lu; to %lu, access %lu, %lu bytes, aligned to %lu, struct %d, array %d; %lu of them\n", b.name.UTF8String, (long)b.type, b.index, b.used, b.argument,
               (unsigned long)b.access, b.bufferDataSize, (unsigned long)b.bufferDataType, b.bufferAlignment, (unsigned long)p.elementType, (unsigned long)p.access, p.dataSize, p.alignment, p.elementStructType != nil, p.elementArrayType != nil,
               ((MTLArgument *)b).arrayLength);
    }
}
static void
described(void)
{
    puts("--- descriptors' buffers");
    NSError *error = nil;
    id<MTLLibrary> l = [dev newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal; struct P { float2 a [[attribute(0)]]; float4 b [[attribute(1)]]; uint c [[attribute(2)]]; };\n"
                                                  "vertex void some(P p [[stage_in]], device float &s [[buffer(4)]]) { s = p.a.x; }\n"
                                                  "vertex void all(P p [[stage_in]], device float4 &s [[buffer(4)]]) { s = p.a.xyxy + p.b + p.c; }\n"
                                                  "vertex void none(P p [[stage_in]], device uint &s [[buffer(4)]], uint i [[vertex_id]]) { s = i; }\n"
                                                  "vertex void nothing(device uint &s [[buffer(4)]], uint i [[vertex_id]]) { s = i; }\n"
                                                  "kernel void kernels(P p [[stage_in]], device float &s [[buffer(4)]]) { s = p.b.x; }"
                                         options:nil error:&error];
    if (!l) {
        printf("%s\n", error.localizedDescription.UTF8String);
        return;
    }
    static const uint8_t from[3][3] = {{0, 0, 0}, {3, 2, 1}, {9, 9, 2}};
    for (int k = 0; k < 3; k++) {
        for (NSString *name in @[@"some", @"all", @"none", @"nothing"]) {
            MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
            d.vertexFunction = [l newFunctionWithName:name], d.rasterizationEnabled = NO;
            MTLVertexDescriptor *v = [MTLVertexDescriptor vertexDescriptor];
            for (int i = 0; i < 3; i++) {
                v.attributes[i].format = i == 0 ? MTLVertexFormatFloat2 : i == 1 ? MTLVertexFormatFloat4 : MTLVertexFormatUInt, v.attributes[i].offset = i * 16, v.attributes[i].bufferIndex = from[k][i];
                v.layouts[from[k][i]].stride = 48 + from[k][i] * 16;
            }
            d.vertexDescriptor = v;
            MTLRenderPipelineReflection *r = nil;
            [dev newRenderPipelineStateWithDescriptor:d options:MTLPipelineOptionBindingInfo | MTLPipelineOptionBufferTypeInfo reflection:&r error:nil];
            bound(name.UTF8String, r.vertexBindings);
        }
        MTLComputePipelineDescriptor *d = [MTLComputePipelineDescriptor new];
        d.computeFunction = [l newFunctionWithName:@"kernels"];
        MTLStageInputOutputDescriptor *v = [MTLStageInputOutputDescriptor stageInputOutputDescriptor];
        for (int i = 0; i < 3; i++) {
            v.attributes[i].format = i == 0 ? MTLAttributeFormatFloat2 : i == 1 ? MTLAttributeFormatFloat4 : MTLAttributeFormatUInt, v.attributes[i].offset = i * 16, v.attributes[i].bufferIndex = from[k][i];
            v.layouts[from[k][i]].stride = 48, v.layouts[from[k][i]].stepFunction = MTLStepFunctionThreadPositionInGridX;
        }
        d.stageInputDescriptor = v;
        MTLComputePipelineReflection *r = nil;
        [dev newComputePipelineStateWithDescriptor:d options:MTLPipelineOptionBindingInfo | MTLPipelineOptionBufferTypeInfo reflection:&r error:nil];
        bound("kernels", r.bindings);
    }
}

// Which of the types go with which.
static void
expressions(void)
{
    static const char *const all[] = {
        "m*2", "2*m", "m/2", "m*u", "m*2.0h", "m*1.0f", "m*true", "h*2.0f", "h*2", "h*2.0h", "m*p", "p*m", "m*hv", "hv*m", "m*iv", "m*bv", "h*v", "m*v.xyz",
        "m*p.xyz", "m*h", "m+h", "m-h", "m==h", "m*m.columns[0]", "float3x3(h)*v", "m*s.f", "m*s.p", "s.p*m", "(m*=2)[0]", "(m*=2.0f)[0]", "(m*=2.0h)[0]",
        "(m/=2.0f)[0]", "(v*=m)", "(m*=m)[0]", "m*float3(1)", "m*{1,2,3}", "+m", "m*v[0]", "m*uint3(1)", "s.f*m", "m*as_type<float>(u)", "v*2", "v*2.0h", "hv*2.0f",
        "hv*v", "v+iv", "p+v", "p*2", "p+hv", "v==iv", "iv*2.0f", "iv+uv", "iv*u", "uv*2", "uv+1", "p*p", "dot(p,v)", "dot(v,hv)", "cross(p,v)", "mix(v,p,0.5)",
        "max(v,0)", "max(v,hv)", "clamp(v,0,1)", "clamp(v,0.0h,1.0h)", "pow(v,2)", "pow(v,2.0f)", "min(u,1)", "max(iv,uv)", "select(v,hv,bv)", "step(0,v)",
        "step(0.5,v)", "smoothstep(0,1,v)", "saturate(p)", "length(p)", "normalize(p)", "distance(p,v)", "fract(u)", "abs(u)", "sqrt(2)", "sqrt(u)", "max(1,2.0f)",
        "max(u,2.0f)", "max(2.0f,2.0h)", "clamp(u,0,5)", "clamp(1.0f,0,1)", "mix(1.0f,2.0f,1)", "mix(1,2,0.5f)", "fma(v,v,1)", "fmod(v,2)", "sign(u)", "floor(u)",
        "reflect(p,v)", "refract(v,v,1)", "faceforward(v,p,v)", "0;m*=m", "0;m*=2", "0;m/=2", "0;m*=transpose(m)", "0;float2x3 a(1);a*=m",
        "0;float2x3 a(1);a*=float2x2(1)", "0;float2x2 a(1);a*=a", "0;v*=m", "0;p*=m", "0;m+=m", "0;m-=m", "0;p*=2", "0;p*=2.0f", "0;p+=1", "0;p+=v", "2*p", "p*2.0f",
        "p*2.0h", "p+1", "p/2", "p-1", "p*u", "p==2", "p>1", "p<2.0f", "p*iv.x", "-p", "-m", "m == m", "m != m", "determinant(m)", "transpose(h) * hv", "packed_int3(iv)*2", "packed_int3(iv)*2.0f", "packed_int3(iv)*u",
        "packed_int3(iv)%2", "packed_int3(iv)<<1", "v*uv", "v+hv", "v<iv", "iv==uv", "iv&uv", "iv<<uv", "iv+short3(iv)", "bv&&bv", "bv&(iv>0)", "iv+bv", "v*bv",
        "bv?v:hv", "bv?v:v", "bv?v:iv", "bv?1.0f:v", "bv?iv:uv", "0;v+=iv", "0;iv+=uv", "0;v=iv", "0;iv=v", "0;v=hv", "0;hv=v", "0;uv=iv", "float3(iv)+v", "iv+1.5f",
        "iv+1u", "uv+-1", "hv*v.x", "hv*u", "hv*1", "u+iv", "char3(iv)+1", "char3(iv)+300", "char3(iv)+u", "uchar3(uv)*2.5f", "~iv", "!iv", "!v", "!bv", "iv||bv",
        "v&&v", "p&&p", "iv>>1", "iv>>1u", "v%2", "v.xy+iv.xy", "v.xy+p.xy", "p.xy*2", "p.x*2", "p[0]*2", "float4(p,1)", "float4(p*2,1)", "float2(p.xy)", "v=p*3",
        "m[0]+p", "m[0]*2", "m[0]+iv"
    };
    for (size_t i = 0; i < sizeof all / sizeof *all; i++) {
        NSString *source = [NSString stringWithFormat:@"#include <metal_stdlib>\nusing namespace metal;\nstruct S { float f; packed_float3 p; };\n"
                                                       "kernel void k(constant float3x3 &M [[buffer(1)]], constant half3x3 &H [[buffer(2)]], constant S &s [[buffer(3)]]) {\n"
                                                       "    float3x3 m = M; half3x3 h = H; packed_float3 p = s.p; float3 v = p; half3 hv = half3(v); int3 iv = int3(v); uint3 uv = uint3(v);\n"
                                                       "    bool3 bv = v > 0; uint u = uv.x; auto r = %s; }\n", all[i]];
        printf("%s: %s\n", all[i], [dev newLibraryWithSource:source options:nil error:nil] ? "compiled" : "refused");
    }
}

int
main(int argc, char **argv)
{
    @autoreleasepool {
        setenv("FINCH_METAL_SOFTWARE", "1", 1);
        dev = MTLCreateSystemDefaultDevice();
        Dl_info where = {};
        dladdr((void *)MTLCreateSystemDefaultDevice, &where);
        printf("%s %s\n", dev.name.UTF8String, where.dli_fname);
        queue = [dev newCommandQueue];
        if (argc > 1 && !strcmp(argv[1], "limits")) {
            limits();
            return 0;
        }
        if (argc > 1 && !strcmp(argv[1], "crashes")) {      /* (a part of the limits, by itself) */
            if ([dev.name isEqual:@"Finch Software Renderer"]) crashes();
            else puts("only for Finch's software device");
            return 0;
        }
        pair(), options(), constants(), names(), errors(), later(), language(), pipelines(), attributes(), arrays(), helpers(), edges(), described(), expressions(), fragments(1), fragments(4);
    }
    return 0;
}
