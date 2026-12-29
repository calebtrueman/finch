/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-metal-conversions-test: what a bool, and numbers of every other kind, become as vectors, packed vectors
 * and matrices: written out, implied, as arguments, among several parts and in constants. And samplers made with
 * nothing said. Each is a kernel compiled from source, on Apple's Metal and on Finch's; what isn't allowed is compared too.
 */
#import "metal-device.h"
#import <Metal/Metal.h>

static id<MTLDevice> dev;
static id<MTLCommandQueue> queue;
static id<MTLBuffer> in, out;

static NSString *const start =
    @"#include <metal_stdlib>\nusing namespace metal;\n"
     "static float4 four(float4 v) { return v; }\nstatic int4 fourInts(int4 v) { return v; }\nstatic half3 threeHalves(half3 v) { return v; }\nstatic bool4 fourBools(bool4 v) { return v; }\n"
     "template <typename T> static vec<T, 2> two(vec<T, 2> v) { return v; }\n"
     "struct Out { device float *o; int n = 1;\n"
     "    template <typename T> void one(T v) { o[n++] = float(v); }\n"
     "    template <typename T, int N> void all(vec<T, N> v) { for (int i = 0; i < N; i++) one(v[i]); }\n"
     "    template <typename T> void put(T v) { one(v); }\n"
     "    template <typename T, int N> void put(vec<T, N> v) { all(v); }\n"
     "    template <typename T, int C, int R> void put(matrix<T, C, R> m) { for (int i = 0; i < C; i++) all(m[i]); }\n"
     "    template <typename T> void put(packed_vec<T, 2> v) { all(vec<T, 2>(v)); }\n"
     "    template <typename T> void put(packed_vec<T, 3> v) { all(vec<T, 3>(v)); }\n"
     "    template <typename T> void put(packed_vec<T, 4> v) { all(vec<T, 4>(v)); }\n};\n";

/* Runs statements that put values, after others outside the kernel; prints the values or what's wrong. */
static void
run(NSString *name, NSString *outside, NSString *inside)
{
    NSString *source = [NSString stringWithFormat:@"%@%@\nkernel void k(device float *o [[buffer(0)]], constant float *x [[buffer(1)]], texture2d<float> t [[texture(0)]]) {\n"
                                                   "    Out out{o}; float g = x[0]; bool yes = g > 0.1, no = g > 0.9; int three = int(x[1]); float half_ = x[0]; float minus = x[2];\n"
                                                   "    (void)yes, (void)no, (void)three, (void)half_, (void)minus;\n    %@\n    o[0] = out.n - 1;\n}\n", start, outside, inside];
    NSError *error = nil;
    id<MTLLibrary> l = [dev newLibraryWithSource:source options:nil error:&error];
    if (!l) {
        NSString *first = @"not compiled";
        for (NSString *line in [error.localizedDescription componentsSeparatedByString:@"\n"])
            if ([line containsString:@": error: "] && [first isEqual:@"not compiled"])
                first = [line substringFromIndex:[line rangeOfString:@": error: "].location + 2];
        printf("%s: %s\n", name.UTF8String, first.UTF8String);
        return;
    }
    id<MTLComputePipelineState> p = [dev newComputePipelineStateWithFunction:[l newFunctionWithName:@"k"] error:&error];
    if (!p) {
        printf("%s: no pipeline: %s\n", name.UTF8String, error.localizedDescription.UTF8String);
        return;
    }
    static id<MTLTexture> texture;
    if (!texture) {
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR32Float width:2 height:2 mipmapped:NO];
        texture = [dev newTextureWithDescriptor:d];
        float texels[] = {1, 2, 3, 4};
        [texture replaceRegion:MTLRegionMake2D(0, 0, 2, 2) mipmapLevel:0 withBytes:texels bytesPerRow:8];
    }
    float *values = out.contents;
    memset(values, 0, out.length);
    id<MTLCommandBuffer> b = [queue commandBuffer];
    id<MTLComputeCommandEncoder> c = [b computeCommandEncoder];
    [c setComputePipelineState:p];
    [c setBuffer:out offset:0 atIndex:0], [c setBuffer:in offset:0 atIndex:1], [c setTexture:texture atIndex:0];
    [c dispatchThreads:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)];
    [c endEncoding];
    [b commit], [b waitUntilCompleted];
    printf("%s:", name.UTF8String);
    for (int i = 1; i <= (int)values[0] && i < 200; i++)
        printf(" %g", values[i]);
    printf("%s\n", b.error ? " (error)" : "");
}
static void
put(NSString *expression)
{
    run(expression, @"", [NSString stringWithFormat:@"out.put(%@);", expression]);
}

int
main(void)
{
    @autoreleasepool {
        dev = TEST_DEVICE();
        queue = [dev newCommandQueue];
        float given[] = {0.5f, 3, -2.75f, 200};
        in = [dev newBufferWithBytes:given length:sizeof given options:MTLResourceStorageModeShared];
        out = [dev newBufferWithLength:1024 options:MTLResourceStorageModeShared];

        NSArray<NSString *> *kinds = @[ @"bool", @"char", @"uchar", @"short", @"ushort", @"int", @"uint", @"long", @"ulong", @"half", @"float" ];
        for (NSString *kind in kinds) {
            for (int n = 2; n <= 4; n++) {
                /* a bool, by every way to a vector */
                NSString *v = [NSString stringWithFormat:@"vec<%@, %d>", kind, n];
                run([v stringByAppendingString:@" of a bool"], @"",
                    [NSString stringWithFormat:@"out.put(%@(yes)); out.put(%@(no)); out.put((%@)yes); out.put(static_cast<%@>(g > .1)); %@ v(yes); out.put(v); v = %@(!no); out.put(v); v = %@{yes}; out.put(v);", v, v, v, v, v, v, v]);
                run([v stringByAppendingString:@" from a bool, implied"], @"", [NSString stringWithFormat:@"%@ v = yes; out.put(v); v = no; out.put(v); v = g > .1; out.put(v);", v]);
                run([v stringByAppendingString:@" of a bool, constant"], [NSString stringWithFormat:@"constant %@ c = %@(true); constexpr constant %@ d = %@(1 < 2);", v, v, v, v],
                    [NSString stringWithFormat:@"out.put(%@(c)); out.put(%@(d)); constexpr %@ e(true); out.put(e); out.put(%@(true)); static_assert(%@(true)[1] == %@(1), \"\");", v, v, v, v, v, kind]);
                run([v stringByAppendingString:@" with a bool in arithmetic"], @"", [NSString stringWithFormat:@"%@ v = %@(%@(three)); out.put(v + yes); out.put(yes * v); out.put(v - yes); v += yes; out.put(v); v *= no; out.put(v);", v, v, kind]);
                run([v stringByAppendingString:@" of the bools of a comparison"], @"", [NSString stringWithFormat:@"out.put(%@(vec<float, %d>(g) > .1)); out.put(%@(vec<bool, %d>(yes))); out.put(%@(vec<int, %d>(three) == three));", v, n, v, n, v, n]);
                run([v stringByAppendingString:@" of numbers"], @"",
                    [NSString stringWithFormat:@"out.put(%@(half_)); out.put(%@(three)); out.put(%@(half(minus))); out.put(%@(vec<int, %d>(-1))); out.put(%@(uchar(three))); out.put(%@(char(-three)));", v, v, v, v, n, v, v]);
            }
            NSString *k = kind;
            run([k stringByAppendingString:@", several parts"], @"",
                [NSString stringWithFormat:@"out.put(vec<%@, 4>(yes, no, yes, three)); out.put(vec<%@, 4>(vec<%@, 2>(yes, no), yes, no)); out.put(vec<%@, 3>(yes, vec<%@, 2>(no, yes))); out.put(vec<%@, 2>(yes, half_)); out.put(vec<%@, 4>(vec<%@, 2>(yes), vec<%@, 2>(no)));", k, k, k, k, k, k, k, k, k]);
            run([k stringByAppendingString:@", a scalar"], @"", [NSString stringWithFormat:@"out.put(%@(yes)); %@ s = yes; out.put(s); s += yes; out.put(s); s = yes ? %@(2) : %@(yes); out.put(s); out.put(vec<%@, 2>(s, yes));", k, k, k, k, k]);
            run([k stringByAppendingString:@", through another vector"], @"",
                [NSString stringWithFormat:@"out.put(float4(vec<%@, 4>(yes))); out.put(int4(vec<%@, 4>(yes))); out.put(half4(vec<%@, 4>(yes))); out.put(bool4(vec<%@, 4>(yes)));", k, k, k, k]);
            if (![k isEqual:@"long"] && ![k isEqual:@"ulong"])
                for (int n = 2; n <= 4; n++) {
                    NSString *p = [NSString stringWithFormat:@"packed_%@%d", k, n];
                    run([p stringByAppendingString:@" of a bool"], @"", [NSString stringWithFormat:@"out.put(%@(yes)); %@ v(no); out.put(v); v[0] = yes; out.put(v); out.put(vec<%@, %d>(%@(yes)) + yes);", p, p, k, n, p]);
                    run([p stringByAppendingString:@" from a bool, implied"], @"", [NSString stringWithFormat:@"%@ v = yes; out.put(v);", p]);
                    run([p stringByAppendingString:@" of parts"], @"", [NSString stringWithFormat:@"%@ v = %@(vec<%@, %d>(yes)); out.put(v);", p, p, k, n]);
                }
        }
        for (NSString *k in @[ @"float", @"half" ])
            for (int c = 2; c <= 4; c++)
                for (int r = 2; r <= 4; r++) {
                    NSString *m = [NSString stringWithFormat:@"%@%dx%d", k, c, r];
                    NSMutableArray *parts = [NSMutableArray array], *columns = [NSMutableArray array];
                    for (int i = 0; i < c * r; i++)
                        [parts addObject:i % 3 ? @"yes" : @"no"];
                    for (int i = 0; i < c; i++)
                        [columns addObject:[NSString stringWithFormat:@"%@%d(yes)", k, r]];
                    put([m stringByAppendingString:@"(yes)"]);
                    put([NSString stringWithFormat:@"%@(%@)", m, [parts componentsJoinedByString:@", "]]);
                    put([NSString stringWithFormat:@"%@(%@)", m, [columns componentsJoinedByString:@", "]]);
                    run([m stringByAppendingString:@", constant"], [NSString stringWithFormat:@"constant %@ c = %@(true);", m, m], [NSString stringWithFormat:@"out.put(%@(c));", m]);
                }
        for (NSString *e in @[
                 @"four(yes)", @"four(g > .1)", @"fourInts(yes)", @"threeHalves(yes)", @"fourBools(yes)", @"fourBools(three)", @"four(three)", @"two<int>(yes)", @"two<float>(no)", @"float4(int4(g > .1))",
                 @"float4(half4(g > .1))", @"float4(float(g > .1))", @"float4(bool4(g > .1))", @"float4(yes, float3(yes))", @"float4(float2(yes), float2(bool2(yes)))", @"float4(1) * float4(yes)", @"float4(2) * yes",
                 @"int4(yes) << 1", @"int4(1) << int4(yes)", @"-int4(yes)", @"~int4(yes)", @"int4(yes) | 2", @"uint4(yes) & 1u", @"yes ? float4(yes) : float4(no)", @"select(float4(2), float4(3), bool4(yes))",
                 @"select(float4(2), float4(3), yes)", @"mix(float4(0), float4(2), float4(yes))", @"step(float4(.2), float4(yes))", @"float4(!yes)", @"float4(yes && no)", @"float4(yes || no)", @"float4(yes + yes)",
                 @"float4(yes == no)", @"float4(any(float2(g) > .1))", @"float4(all(bool4(yes)))", @"float4(isnan(g))", @"float4(as_type<uint>(g) == 0x3f000000)", @"dot(float3(yes), float3(yes))",
                 @"fract(sin(float2(yes)))", @"int4(true) + int4(1 > 2)", @"uint4(true)", @"float4(uchar(true))", @"as_type<uint4>(int4(yes))", @"as_type<int>(char4(yes))", @"ushort4(yes).x", @"float4(yes).xyz",
                 @"vec<bool, 4>(yes) == vec<bool, 4>(true)", @"bool4(yes) && bool4(no)", @"!bool4(yes)", @"clamp(int4(yes), 0, 5)", @"abs(int4(yes))", @"popcount(int4(yes))", @"float4(minus < 0) * minus",
                 @"(float4)(minus < 0)", @"float4(bool(three))", @"int4(bool(minus))", @"uint4(float4(yes))", @"float4(uint4(yes)) / 255", @"unpack_unorm4x8_to_float(uint(yes) * 255)" ])
            put(e);

        /* vectors of bools are numbers of one bit */
        for (NSString *e in @[ @"a + b", @"a - b", @"a * b", @"a & b", @"a | b", @"a ^ b", @"a && b", @"a || b", @"a == b", @"a != b", @"a < b", @"a >= b", @"~a", @"-a", @"+a", @"!a",
                 @"a + true", @"true - a", @"a & true", @"a ? a : b", @"a.x + b.x", @"bool(a.x + a.y)", @"a + 1", @"a * three", @"a * 2.0f", @"a & 1" ])
            run([NSString stringWithFormat:@"bools: %@", e], @"", [NSString stringWithFormat:@"bool4 a(yes, yes, no, no), b(yes, no, yes, no); out.put(%@);", e]);
        for (NSString *e in @[ @"a += b", @"a -= b", @"a *= b", @"a &= b", @"a |= b", @"a ^= b", @"a += yes", @"a &= yes", @"a.x += yes" ])
            run([NSString stringWithFormat:@"bools: %@", e], @"", [NSString stringWithFormat:@"bool4 a(yes, yes, no, no), b(yes, no, yes, no); %@; out.put(a);", e]);

        run(@"a sampler with nothing said", @"", @"constexpr sampler s; out.put(t.sample(s, float2(.6))); out.put(t.sample(s, float2(1.4, .1))); out.put(t.sample(s, float2(-1)));");
        run(@"beside the function", @"constexpr sampler s;", @"out.put(t.sample(s, float2(.3))); out.put(t.sample(s, float2(1.4, .1)));");
        run(@"beside the function, constant", @"constexpr constant sampler s;", @"out.put(t.sample(s, float2(.3)));");
        run(@"with empty parentheses", @"", @"constexpr sampler s = sampler(); out.put(t.sample(s, float2(.6))); out.put(t.sample(sampler(), float2(.6)));");
        run(@"with empty braces", @"", @"constexpr sampler s{}; out.put(t.sample(s, float2(.6)));");
        run(@"not constexpr", @"", @"sampler s; out.put(t.sample(s, float2(.6)));");
        run(@"static constexpr", @"", @"static constexpr sampler s; out.put(t.sample(s, float2(.6)));");
        run(@"const", @"", @"const sampler s; out.put(t.sample(s, float2(.6)));");
        run(@"beside one that's told", @"", @"constexpr sampler s, l(filter::linear); out.put(t.sample(s, float2(.6))); out.put(t.sample(l, float2(.6)));");
    }
    return 0;
}
