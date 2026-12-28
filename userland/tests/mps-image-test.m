// SPDX-License-Identifier: MIT OR Apache-2.0
// MetalPerformanceShaders' image filters: properties, archives, and what each makes of small images, with offsets, clips, edges and formats.
// On macOS's device and Finch's; the first line differs.
#import <MetalPerformanceShaders/MetalPerformanceShaders.h>
#import <dlfcn.h>
#import <objc/runtime.h>

enum { W = 11, H = 8 };
static id<MTLDevice> dev;
static id<MTLCommandQueue> queue;
static MTLPixelFormat from = MTLPixelFormatRGBA32Float, to = MTLPixelFormatRGBA32Float;
static NSUInteger outW = W, outH = H;

static NSUInteger channels(MTLPixelFormat f) { return f == MTLPixelFormatR32Float || f == MTLPixelFormatR8Unorm ? 1 : f == MTLPixelFormatRG32Float ? 2 : 4; }
static BOOL bytes(MTLPixelFormat f) { return f == MTLPixelFormatR8Unorm || f == MTLPixelFormatRGBA8Unorm; }
static id<MTLTexture>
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
static void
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
            for (NSUInteger c = 0; c < n; c++) printf(c ? ",%.4g" : "%.4g", roundf(v[(y * w + x) * n + c] * 1000) / 1000 + 0.f);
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
static MPSKernel *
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
static void
region(MPSRegion r)
{
    printf("  region %g %g %g, %g %g %g\n", r.origin.x, r.origin.y, r.origin.z, r.size.width, r.size.height, r.size.depth);
}
static MPSOffset shift = {-2, 1, 0};
static void
apply(MPSUnaryImageKernel *k)
{
    id<MTLTexture> d = make(to, outW, outH, 0);
    id<MTLCommandBuffer> c = [queue commandBuffer];
    [k encodeToCommandBuffer:c sourceTexture:make(from, W, H, 1) destinationTexture:d];
    finish(c), show(d);
}
/* Gaussians and Lanczos' filter are near what they should be, on macOS too, so what they should be is worked out here.
 * scale 0: a Gaussian of that sigma, else source pixels to one of the destination, and where the first looks. */
static double sigma;
static double
weight(double x, double scale)
{
    if (scale) return x /= MAX(scale, 1), fabs(x) >= 3 ? 0 : x ? 3 * sin(M_PI * x) * sin(M_PI * x / 3) / (M_PI * M_PI * x * x) : 1;
    return sigma < 1 ? exp(-x * x / (2 * sigma * sigma)) : erf((x + 0.5) / (sigma * M_SQRT2)) - erf((x - 0.5) / (sigma * M_SQRT2));
}
static void
near(const char *what, MPSUnaryImageKernel *k, MPSScaleTransform by, MPSOffset offset)
{
    id<MTLTexture> s = make(from, W, H, 1), d = make(to, outW, outH, 0);
    id<MTLCommandBuffer> c = [queue commandBuffer];
    [k encodeToCommandBuffer:c sourceTexture:s destinationTexture:d], finish(c);
    float in[H][W][4], out[outH][outW][4];
    [s getBytes:in bytesPerRow:sizeof in[0] fromRegion:MTLRegionMake2D(0, 0, W, H) mipmapLevel:0], [d getBytes:out bytesPerRow:outW * 16 fromRegion:MTLRegionMake2D(0, 0, outW, outH) mipmapLevel:0];
    double worst = 0;
    int kept = 0, x0 = (int)k.clipRect.origin.x, y0 = (int)k.clipRect.origin.y, x1 = (int)MIN(k.clipRect.size.width, outW - x0) + x0, y1 = (int)MIN(k.clipRect.size.height, outH - y0) + y0;
    for (int y = 0; y < (int)outH; y++)
        for (int x = 0; x < (int)outW; x++) {
            if (x < x0 || x >= x1 || y < y0 || y >= y1) { kept += out[y][x][0] == -7; continue; }
            double atX = sigma ? x - x0 + offset.x : (x - x0 + 0.5 - by.translateX) / by.scaleX - 0.5, atY = sigma ? y - y0 + offset.y : (y - y0 + 0.5 - by.translateY) / by.scaleY - 0.5;
            double sum[4] = {}, all = 0;
            for (int v = -30; v < 40; v++)
                for (int u = -30; u < 40; u++) {
                    double w = weight(u - atX, sigma ? 0 : 1 / by.scaleX) * weight(v - atY, sigma ? 0 : 1 / by.scaleY);
                    all += w;
                    if (k.edgeMode == MPSImageEdgeModeZero && (u < 0 || v < 0 || u >= W || v >= H)) continue;
                    for (int n = 0; n < 4; n++) sum[n] += w * in[MIN(MAX(v, 0), H - 1)][MIN(MAX(u, 0), W - 1)][n];
                }
            for (int n = 0; n < 4; n++) worst = MAX(worst, fabs(sum[n] / all - out[y][x][n]));
        }
    printf("%s, edge %lu: %s", what, k.edgeMode, worst < 0.01 ? "as it should be" : [NSString stringWithFormat:@"%g off", worst].UTF8String);
    if (sigma) printf(", %d pixels left alone", kept);        /* (macOS's Lanczos writes some rows below its clip) */
    printf("\n");
}
/* Whole, then from the archive with an offset and a clip. */
static void
nearly(const char *what, MPSUnaryImageKernel *k, MPSScaleTransform by)
{
    for (int e = 0; e < 2; e++) k.edgeMode = (MPSImageEdgeMode)e, near(what, k, by, k.offset);
    k = (MPSUnaryImageKernel *)archive(k);
    k.offset = shift, k.clipRect = MTLRegionMake2D(1, 2, 7, 5);
    for (int e = 0; e < 2; e++) k.edgeMode = (MPSImageEdgeMode)e, near("  part", k, by, shift);
}
/* edges: how many of the edge modes to try. */
static void
try(const char *name, MPSUnaryImageKernel *k, int edges)
{
    printf("--- %s: %s, offset %ld %ld, edge %lu, clip %lu %lu\n", name, object_getClassName(k), k.offset.x, k.offset.y, k.edgeMode, k.clipRect.origin.x, k.clipRect.size.width);
    if (![k isKindOfClass:MPSImageScale.class] || ((MPSImageScale *)k).scaleTransform) region([k sourceRegionForDestinationSize:MTLSizeMake(20, 10, 1)]);
    MPSUnaryImageKernel *back = (MPSUnaryImageKernel *)archive(k);
    apply(back ?: k);
    MPSUnaryImageKernel *moved = [k copy];
    moved.offset = shift, moved.clipRect = MTLRegionMake2D(1, 2, 7, 5);
    if (![k isKindOfClass:MPSImageScale.class] || ((MPSImageScale *)k).scaleTransform) region([moved sourceRegionForDestinationSize:MTLSizeMake(20, 10, 1)]);
    for (int e = 0; e < edges; e++) printf(" edge %d\n", e), moved.edgeMode = (MPSImageEdgeMode)e, apply(moved);
}

static void
arithmetic(void)
{
    for (Class class in @[MPSImageAdd.class, MPSImageSubtract.class, MPSImageMultiply.class, MPSImageDivide.class]) {
        MPSImageArithmetic *k = [[class alloc] initWithDevice:dev];
        printf("--- %s: %g %g %g, strides %lu %lu %lu, %lu %lu %lu, limits %g %g, edges %lu %lu\n", class_getName(class), k.primaryScale, k.secondaryScale, k.bias, k.primaryStrideInPixels.width, k.primaryStrideInPixels.height, k.primaryStrideInPixels.depth, k.secondaryStrideInPixels.width, k.secondaryStrideInPixels.height, k.secondaryStrideInPixels.depth, k.minimumValue, k.maximumValue, k.primaryEdgeMode, k.secondaryEdgeMode);
        for (int n = 0; n < 4; n++) {
            if (n) k.primaryScale = 2, k.secondaryScale = 0.5f, k.bias = 0.25f;
            if (n > 1) k.primaryOffset = (MPSOffset){1, -1, 0}, k.secondaryOffset = (MPSOffset){-3, 2, 0}, k.clipRect = MTLRegionMake2D(2, 1, 6, 5), k.secondaryEdgeMode = MPSImageEdgeModeClamp, k.minimumValue = 0.3f, k.maximumValue = 1.5f;
            if (n > 2) k.primaryStrideInPixels = MTLSizeMake(1, 0, 0), k.secondaryStrideInPixels = MTLSizeMake(0, 1, 0);
            if (n == 3) archive(k);
            id<MTLTexture> d = make(to, W, H, 0);
            id<MTLCommandBuffer> c = [queue commandBuffer];
            [k encodeToCommandBuffer:c primaryTexture:make(from, W, H, 1) secondaryTexture:make(from, W, H, 2) destinationTexture:d];
            finish(c), show(d);
            region([k primarySourceRegionForDestinationSize:MTLSizeMake(20, 10, 1)]), region([k secondarySourceRegionForDestinationSize:MTLSizeMake(20, 10, 1)]);
        }
    }
}

int
main(int argc, char **argv)
{
    @autoreleasepool {
        setenv("FINCH_METAL_SOFTWARE", "1", 1);
        dev = MTLCreateSystemDefaultDevice();
        Dl_info where = {};
        dladdr((void *)MPSSupportsMTLDevice, &where);
        printf("%s %s\n", dev.name.UTF8String, where.dli_fname);
        queue = [dev newCommandQueue];
        const char *only = argc > 1 ? argv[1] : NULL;
#define PART(name) if (!only || !strcmp(only, name))
        PART("arithmetic") arithmetic();
        const float gray[] = {0.5f, 0.25f, 0.125f};
        PART("threshold") {
            MPSImageThresholdBinary *b = [[MPSImageThresholdBinary alloc] initWithDevice:dev thresholdValue:0.4f maximumValue:0.9f linearGrayColorTransform:NULL];
            printf("%g %g %g %g %g\n", b.thresholdValue, b.maximumValue, b.transform[0], b.transform[1], b.transform[2]);
            NSArray *all = @[b, [[MPSImageThresholdBinary alloc] initWithDevice:dev thresholdValue:0.4f maximumValue:0.9f linearGrayColorTransform:gray], [[MPSImageThresholdBinaryInverse alloc] initWithDevice:dev thresholdValue:0.4f maximumValue:0.9f linearGrayColorTransform:gray],
                [[MPSImageThresholdTruncate alloc] initWithDevice:dev thresholdValue:0.4f linearGrayColorTransform:gray], [[MPSImageThresholdToZero alloc] initWithDevice:dev thresholdValue:0.4f linearGrayColorTransform:gray], [[MPSImageThresholdToZeroInverse alloc] initWithDevice:dev thresholdValue:0.4f linearGrayColorTransform:gray]];
            for (MPSUnaryImageKernel *k in all) {
                from = MTLPixelFormatRGBA32Float, to = MTLPixelFormatR32Float, try("threshold", k, 2);
                from = MTLPixelFormatR32Float, apply(k);
                from = to = MTLPixelFormatRGBA32Float, apply(k);
            }
        }
        PART("area") {
            try("area max", [[MPSImageAreaMax alloc] initWithDevice:dev kernelWidth:3 kernelHeight:5], 2);
            try("area min", [[MPSImageAreaMin alloc] initWithDevice:dev kernelWidth:5 kernelHeight:1], 2);
            /* (The middle column is 0: macOS takes it for that whatever it is.) */
            const float probe[] = {0.25f, 0, 0.5f, 0.0625f, 0, 0.375f, 0.75f, 0, 0.25f};
            try("dilate", [[MPSImageDilate alloc] initWithDevice:dev kernelWidth:3 kernelHeight:3 values:probe], 1);
            try("erode", [[MPSImageErode alloc] initWithDevice:dev kernelWidth:3 kernelHeight:3 values:probe], 1);
        }
        PART("convolution") {
            const float odd[] = {1, 2, 3, 4, 5, 6, 7, 8, 9}, long3[] = {0.25f, 0.5f, 0.125f}, any[] = {1, -2, 3, 0.5f, 0.25f, 0, -1, 2, 1, 1, 0.125f, 0, 0, 3, -4};
            MPSImageConvolution *k = [[MPSImageConvolution alloc] initWithDevice:dev kernelWidth:3 kernelHeight:3 weights:odd];
            printf("%lu %lu %g\n", k.kernelWidth, k.kernelHeight, k.bias);
            k.bias = 0.5f;
            try("convolution", k, 2);
            try("one row", [[MPSImageConvolution alloc] initWithDevice:dev kernelWidth:3 kernelHeight:1 weights:long3], 2);
            try("five by three", [[MPSImageConvolution alloc] initWithDevice:dev kernelWidth:5 kernelHeight:3 weights:any], 1);
            MPSImageLaplacian *l = [[MPSImageLaplacian alloc] initWithDevice:dev];
            l.bias = 0.25f, try("laplacian", l, 2);
            try("box", [[MPSImageBox alloc] initWithDevice:dev kernelWidth:3 kernelHeight:5], 2);
            try("tent", [[MPSImageTent alloc] initWithDevice:dev kernelWidth:5 kernelHeight:3], 2);
            from = to = MTLPixelFormatRGBA8Unorm;
            try("bytes", k, 1);
            from = to = MTLPixelFormatRGBA32Float;
        }
        PART("sobel") {
            to = MTLPixelFormatR32Float;
            MPSImageSobel *s = [[MPSImageSobel alloc] initWithDevice:dev];
            printf("%g %g %g\n", s.colorTransform[0], s.colorTransform[1], s.colorTransform[2]);
            try("sobel", s, 2), try("sobel's own gray", [[MPSImageSobel alloc] initWithDevice:dev linearGrayColorTransform:gray], 1);
            from = MTLPixelFormatR32Float, apply(s), from = to = MTLPixelFormatRGBA32Float, apply(s);
        }
        PART("gauss") for (NSNumber *n in @[@0.5f, @0.9f, @1.f, @2.f, @3.f]) sigma = n.floatValue, nearly([NSString stringWithFormat:@"gauss %@", n].UTF8String, [[MPSImageGaussianBlur alloc] initWithDevice:dev sigma:n.floatValue], (MPSScaleTransform){});
        sigma = 0;
        PART("median") {
            printf("%lu %lu\n", MPSImageMedian.minKernelDiameter, MPSImageMedian.maxKernelDiameter);
            from = to = MTLPixelFormatRGBA8Unorm, shift.x = 3;        /* (macOS's medians and integrals take a negative offset for a very large one) */
            for (NSUInteger n = 3; n <= 7; n += 2) try("median", [[MPSImageMedian alloc] initWithDevice:dev kernelDiameter:n], 2);
            from = to = MTLPixelFormatRGBA32Float, shift.x = -2;
        }
        PART("whole") {
            outW = H, outH = W, try("transpose", [[MPSImageTranspose alloc] initWithDevice:dev], 0), outW = W, outH = H;
            shift.x = 3;
            try("integral", [[MPSImageIntegral alloc] initWithDevice:dev], 2);
            try("integral of squares", [[MPSImageIntegralOfSquares alloc] initWithDevice:dev], 1);
            shift.x = -2, outW = 2, outH = 1;
            for (Class class in @[MPSImageStatisticsMinAndMax.class, MPSImageStatisticsMeanAndVariance.class, MPSImageStatisticsMean.class]) {
                MPSImageStatisticsMean *k = [[class alloc] initWithDevice:dev];
                try("statistics", k, 0);
                k.clipRectSource = MTLRegionMake2D(2, 1, 5, 100), apply(k);
            }
            for (Class class in @[MPSImageReduceRowMin.class, MPSImageReduceRowMax.class, MPSImageReduceRowMean.class, MPSImageReduceRowSum.class, MPSImageReduceColumnMin.class, MPSImageReduceColumnMax.class, MPSImageReduceColumnMean.class, MPSImageReduceColumnSum.class]) {
                MPSImageReduceUnary *k = [[class alloc] initWithDevice:dev];
                BOOL row = [NSStringFromClass(class) containsString:@"Row"];
                outW = row ? 1 : W, outH = row ? H : 1;
                try("reduce", k, 0);
                k.clipRectSource = MTLRegionMake2D(2, 1, 5, 4), apply(k);
            }
            outW = W, outH = H;
        }
        PART("scale") {
            MPSImageBilinearScale *k = [[MPSImageBilinearScale alloc] initWithDevice:dev];
            printf("transform %d\n", k.scaleTransform != NULL);
            outW = 22, outH = 16, try("up", k, 2), outW = 5, outH = 4, try("down", k, 0), outW = W, outH = H;
            MPSScaleTransform t = {1.5, 0.75, 1, -0.5};
            k.scaleTransform = &t;
            printf("kept %d %g\n", k.scaleTransform != &t, k.scaleTransform->scaleX);
            try("transformed", k, 2);
            MPSImageLanczosScale *l = [[MPSImageLanczosScale alloc] initWithDevice:dev];
            outW = 22, outH = 16, nearly("lanczos up", l, (MPSScaleTransform){2, 2, 0, 0}), outW = 5, outH = 4, nearly("lanczos down", l, (MPSScaleTransform){5. / W, 4. / H, 0, 0});
            outW = W, outH = H, l.scaleTransform = &t, nearly("lanczos transformed", l, t);
            region([l sourceRegionForDestinationSize:MTLSizeMake(20, 10, 1)]);
        }
        PART("place") {
            /* In place, with a texture that can't be written, and a slice of many. */
            MPSImageAreaMax *k = [[MPSImageAreaMax alloc] initWithDevice:dev kernelWidth:3 kernelHeight:3];
            id<MTLTexture> t = make(from, W, H, 1), same = t;
            id<MTLCommandBuffer> c = [queue commandBuffer];
            BOOL done = [k encodeToCommandBuffer:c inPlaceTexture:&t fallbackCopyAllocator:^id<MTLTexture> NS_RETURNS_RETAINED(MPSKernel *kernel, id<MTLCommandBuffer> buffer, id<MTLTexture> source) {
              printf("asked for a copy\n");
              return make(source.pixelFormat, source.width, source.height, 0);
            }];
            finish(c), printf("in place %d\n", done), printf("the same texture %d\n", t == same), show(t);
            MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:from width:4 height:3 mipmapped:NO];
            d.textureType = MTLTextureType2DArray, d.arrayLength = 3, d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite | MTLTextureUsagePixelFormatView;
            id<MTLTexture> many = [dev newTextureWithDescriptor:d], into = [dev newTextureWithDescriptor:d];
            float v[48];
            for (NSUInteger i = 0; i < 3; i++) {
                for (int n = 0; n < 48; n++) v[n] = (float)(n + 100 * i);
                [many replaceRegion:MTLRegionMake2D(0, 0, 4, 3) mipmapLevel:0 slice:i withBytes:v bytesPerRow:64 bytesPerImage:192];
                for (int n = 0; n < 48; n++) v[n] = -7;
                [into replaceRegion:MTLRegionMake2D(0, 0, 4, 3) mipmapLevel:0 slice:i withBytes:v bytesPerRow:64 bytesPerImage:192];
            }
            k.offset = (MPSOffset){0, 0, 1}, k.clipRect = MTLRegionMake3D(1, 0, 0, 2, 3, 2);
            c = [queue commandBuffer], [k encodeToCommandBuffer:c sourceTexture:many destinationTexture:into], finish(c);
            for (MPSUnaryImageKernel *one in @[k, [[MPSImageBox alloc] initWithDevice:dev kernelWidth:3 kernelHeight:3], [[MPSImageTent alloc] initWithDevice:dev kernelWidth:3 kernelHeight:1], [[MPSImageGaussianBlur alloc] initWithDevice:dev sigma:0], [[MPSImageGaussianBlur alloc] initWithDevice:dev sigma:0.5f], [[MPSImageSobel alloc] initWithDevice:dev]]) {
                t = same = make(from, W, H, 1);
                c = [queue commandBuffer], done = [one encodeToCommandBuffer:c inPlaceTexture:&t fallbackCopyAllocator:nil], finish(c);
                printf("%s in place: %d, the same texture %d\n", object_getClassName(one), done, t == same);
                if ([one isKindOfClass:MPSImageBox.class]) show(t);
            }
            t = make(from, W, H, 1), same = make(from, W, H, 2), c = [queue commandBuffer];
            done = [[[MPSImageAdd alloc] initWithDevice:dev] encodeToCommandBuffer:c inPlacePrimaryTexture:&t secondaryTexture:same fallbackCopyAllocator:nil], finish(c), printf("MPSImageAdd in place: %d\n", done);
            for (NSUInteger i = 0; i < 3; i++) printf(" slice %lu\n", i), show([into newTextureViewWithPixelFormat:from textureType:MTLTextureType2D levels:NSMakeRange(0, 1) slices:NSMakeRange(i, 1)]);
        }
    }
    return 0;
}
