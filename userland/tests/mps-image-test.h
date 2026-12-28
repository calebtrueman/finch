// SPDX-License-Identifier: MIT OR Apache-2.0
// What the tests of MetalPerformanceShaders' image filters share: small pictures, and what an archive holds.
#import "metal-device.h"
#import <MetalPerformanceShaders/MetalPerformanceShaders.h>
#import <dlfcn.h>
#import <objc/runtime.h>

enum { W = 11, H = 8 };
static id<MTLDevice> dev;
static id<MTLCommandQueue> queue;
static __unused MTLPixelFormat from = MTLPixelFormatRGBA32Float, to = MTLPixelFormatRGBA32Float;
static __unused NSUInteger outW = W, outH = H;

static NSUInteger channels(MTLPixelFormat f) { return f == MTLPixelFormatR32Float || f == MTLPixelFormatR8Unorm ? 1 : f == MTLPixelFormatRG32Float ? 2 : 4; }
static BOOL bytes(MTLPixelFormat f) { return f == MTLPixelFormatR8Unorm || f == MTLPixelFormatRGBA8Unorm; }
static __unused id<MTLTexture>
make(MTLPixelFormat format, NSUInteger w, NSUInteger h, int fill)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:w height:h mipmapped:NO];
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    id<MTLTexture> t = [dev newTextureWithDescriptor:d];
    NSUInteger n = channels(format) * w * h;
    float v[n];
    uint8_t b[n];
    uint32_t seed = (uint32_t)fill * 7919 + 17;
    for (NSUInteger i = 0; i < n; i++) seed = seed * 1103515245 + 12345, b[i] = fill ? (uint8_t)(seed >> 16) : 0, v[i] = fill ? (float)(seed >> 16 & 63) / 64 : -7;
    if (bytes(format)) [t replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:b bytesPerRow:channels(format) * w];
    else [t replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:v bytesPerRow:channels(format) * w * 4];
    return t;
}
/* What numbers are rounded to; a little more is added, as many are just between two (0.4375). */
static float places = 1000;
static __unused void
show(id<MTLTexture> t)
{
    NSUInteger n = channels(t.pixelFormat), w = t.width, h = t.height;
    float v[n * w * h];
    uint8_t b[n * w * h];
    if (bytes(t.pixelFormat)) {
        [t getBytes:b bytesPerRow:n * w fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0];
        for (NSUInteger i = 0; i < n * w * h; i++) v[i] = b[i];
    } else [t getBytes:v bytesPerRow:n * w * 4 fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0];
    for (NSUInteger y = 0; y < h; y++) {
        for (NSUInteger x = 0; x < w; x++) {
            printf(" ");
            for (NSUInteger c = 0; c < n; c++) printf(c ? ",%.4g" : "%.4g", roundf(v[(y * w + x) * n + c] * places + 0.013f) / places + 0.f);
        }
        printf("\n");
    }
}
static void
finish(id<MTLCommandBuffer> c)
{
    [c commit], [c waitUntilCompleted];
    if (c.status != MTLCommandBufferStatusCompleted) printf("status %ld: %s\n", (long)c.status, c.error.localizedDescription.UTF8String);
}
/* What an archive holds, and that a kernel that comes out of it is the same. */
static __unused MPSKernel *
archive(MPSKernel *k)
{
    NSError *error = nil;
    NSData *data = [NSKeyedArchiver archivedDataWithRootObject:k requiringSecureCoding:YES error:&error];
    NSArray *objects = [NSPropertyListSerialization propertyListWithData:data options:0 format:nil error:&error][@"$objects"];
    NSDictionary *o = objects[1];
    static int bases;
    BOOL base = [k isKindOfClass:MPSUnaryImageKernel.class] ? !(bases & 1) : !(bases & 2);
    bases |= [k isKindOfClass:MPSUnaryImageKernel.class] ? 1 : 2;
    for (NSString *key in [o.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        if ([key hasPrefix:@"MPSKernel."] || [key hasPrefix:@"$"] || (!base && [key hasPrefix:@"MPSImage"] && [key containsString:@"aryKernel."])) continue;
        id v = o[key];
        if (![v isKindOfClass:NSNumber.class] && ![v isKindOfClass:NSData.class]) v = objects[[[[v description] componentsSeparatedByString:@"value = "].lastObject intValue]];
        NSMutableString *all = [NSMutableString new];
        if ([v isKindOfClass:NSData.class]) for (NSUInteger i = 0; i < MIN([v length], 80u); i++) [all appendFormat:@"%02x", ((const uint8_t *)[v bytes])[i]];
        printf("  %s = %s\n", key.UTF8String, [v isKindOfClass:NSData.class] ? [NSString stringWithFormat:@"%lu bytes %@", [v length], all].UTF8String : [v isKindOfClass:NSNumber.class] ? [v description].UTF8String : object_getClassName(v));
    }
    MPSKernel *back = [MPSKeyedUnarchiver unarchivedObjectOfClass:k.class fromData:data device:dev error:&error];
    if (!back) printf("  not read back: %s\n", error.localizedDescription.UTF8String);
    return back;
}
/* The device, and which library this is. */
static void
beginAs(const char *file)
{
    setenv("FINCH_METAL_SOFTWARE", "1", 1);
    dev = testDevice(file, NULL);
    Dl_info where = {};
    dladdr((void *)MPSSupportsMTLDevice, &where);
    printf("%s %s\n", dev.name.UTF8String, where.dli_fname);
    queue = [dev newCommandQueue];
}
#define begin() beginAs(__FILE_NAME__)
