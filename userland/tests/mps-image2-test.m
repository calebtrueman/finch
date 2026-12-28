// SPDX-License-Identifier: MIT OR Apache-2.0
// MetalPerformanceShaders' other image filters: histograms, pyramids, distances, keypoints, the guided filter, Canny's edges, copies to and from matrices.
// On macOS's device and Finch's; the first line differs.
#import "mps-image-test.h"

static id<MTLTexture>
filled(MTLPixelFormat format, NSUInteger w, NSUInteger h, NSUInteger levels, float (^value)(NSUInteger x, NSUInteger y, NSUInteger c))
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:w height:h mipmapped:NO];
    d.mipmapLevelCount = levels, d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite | MTLTextureUsagePixelFormatView;
    id<MTLTexture> t = [dev newTextureWithDescriptor:d];
    for (NSUInteger l = 0; l < levels; l++, w = MAX(w / 2, 1u), h = MAX(h / 2, 1u)) {
        NSUInteger n = channels(format);
        float v[n * w * h];
        uint8_t b[n * w * h];
        for (NSUInteger i = 0; i < n * w * h; i++) v[i] = l ? -7 : value(i / n % w, i / n / w, i % n), b[i] = (uint8_t)MAX(v[i], 0);
        if (bytes(format)) [t replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:l withBytes:b bytesPerRow:n * w];
        else [t replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:l withBytes:v bytesPerRow:n * w * 4];
    }
    return t;
}
static void
levels(id<MTLTexture> t)
{
    for (NSUInteger l = 0; l < t.mipmapLevelCount; l++) printf(" level %lu\n", l), show([t newTextureViewWithPixelFormat:t.pixelFormat textureType:MTLTextureType2D levels:NSMakeRange(l, 1) slices:NSMakeRange(0, 1)]);
}
static float (^noise)(NSUInteger, NSUInteger, NSUInteger) = ^float(NSUInteger x, NSUInteger y, NSUInteger c) { return (float)((x * 37 + y * 101 + c * 59 + x * y * 13) % 64) / 64; };

static void
counts(id<MTLBuffer> b, NSUInteger from_, NSUInteger bins, NSUInteger n)
{
    const uint32_t *v = (const uint32_t *)((const char *)b.contents + from_);
    for (NSUInteger c = 0; c < n; c++) {
        printf("  ");
        for (NSUInteger i = 0; i < bins; i++) printf(" %u", v[c * bins + i]);
        printf("\n");
    }
}
/* A specification finds the first bin with as much below; macOS's is some bins off when none has exactly that. */
static BOOL
alike(id<MTLTexture> t, id<MTLTexture> d, id<MTLBuffer> b, MPSImageHistogramInfo info)
{
    float in[H][W][4], out[H][W][4];
    uint8_t v[2][H][W][4];
    if (bytes(t.pixelFormat)) {
        [t getBytes:v[0] bytesPerRow:W * 4 fromRegion:MTLRegionMake2D(0, 0, W, H) mipmapLevel:0], [d getBytes:v[1] bytesPerRow:W * 4 fromRegion:MTLRegionMake2D(0, 0, W, H) mipmapLevel:0];
        for (int i = 0; i < H * W * 4; i++) (&in[0][0][0])[i] = (&v[0][0][0][0])[i] / 255.f, (&out[0][0][0])[i] = (&v[1][0][0][0])[i] / 255.f;
    } else [t getBytes:in bytesPerRow:W * 16 fromRegion:MTLRegionMake2D(0, 0, W, H) mipmapLevel:0], [d getBytes:out bytesPerRow:W * 16 fromRegion:MTLRegionMake2D(0, 0, W, H) mipmapLevel:0];
    NSUInteger bins = info.numberOfHistogramEntries;
    float worst = 0;
    for (int i = 0; i < H * W * 4; i++) {
        int c = i % 4;
        float value = (&in[0][0][0])[i], low = info.minPixelValue[c], high = info.maxPixelValue[c], want = value;
        if (c < 3 || info.histogramForAlpha) {
            const uint32_t *one = (const uint32_t *)b.contents + (NSUInteger)c * bins, *two = one + 2048;
            NSUInteger at = MIN((NSUInteger)((MIN(MAX(value, low), high) - low) / (high - low) * bins), bins - 1), z = 0;
            uint32_t sum = 0, below = two[0];
            for (NSUInteger j = 0; j <= at; j++) sum += one[j];
            while (z < bins - 1 && below < sum) below += two[++z];
            want = low + (float)z / bins * (high - low);
        }
        worst = MAX(worst, fabsf(want - (&out[0][0][0])[i]) / (c < 3 || info.histogramForAlpha ? high - low : 1));
    }
    if (worst >= 0.07f) printf("%g\n", worst);
    return worst < 0.07f;
}
static void
histograms(void)
{
    MPSImageHistogramInfo info = {16, NO, {0, 0, 0, 0}, {1, 1, 1, 1}};
    MPSImageHistogram *k = [[MPSImageHistogram alloc] initWithDevice:dev histogramInfo:&info];
    printf("--- histogram: zero %d, threshold %g %g, clip %lu %lu, entries %lu\n", k.zeroHistogram, k.minPixelThresholdValue.x, k.minPixelThresholdValue.w, k.clipRectSource.origin.x, k.clipRectSource.size.width, k.histogramInfo.numberOfHistogramEntries);
    const MTLPixelFormat formats[] = {MTLPixelFormatR8Unorm, MTLPixelFormatRG8Unorm, MTLPixelFormatRGBA8Unorm, MTLPixelFormatR32Float, MTLPixelFormatRGBA32Float};
    for (int i = 0; i < 5; i++) printf(" %lu", [k histogramSizeForSourceFormat:formats[i]]);
    printf("\n");
    archive(k);
    id<MTLBuffer> b = [dev newBufferWithLength:16384 options:MTLResourceStorageModeShared];
    for (int n = 0; n < 8; n++) {
        MTLPixelFormat f = n & 1 ? MTLPixelFormatRGBA8Unorm : MTLPixelFormatRGBA32Float;
        if (n == 4 || n == 5) info = (MPSImageHistogramInfo){16, YES, {0.25f, 0.1f, 0, 0.5f}, {0.75f, 0.6f, 0.5f, 1}};
        if (n > 5) info = (MPSImageHistogramInfo){256, YES, {0, 0, 0, 0}, {1, 1, 1, 1}}, f = n == 6 ? MTLPixelFormatR32Float : MTLPixelFormatR8Unorm;
        k = [[MPSImageHistogram alloc] initWithDevice:dev histogramInfo:&info];
        if (n == 2 || n == 3) k.clipRectSource = MTLRegionMake2D(3, 1, 5, 100), k.zeroHistogram = NO;        /* (macOS doesn't look at minPixelThresholdValue) */
        for (int i = 0; i < 2048; i++) ((uint32_t *)b.contents)[i] = n == 2 || n == 3 ? 1000 : 77;
        id<MTLCommandBuffer> c = [queue commandBuffer];
        [k encodeToCommandBuffer:c sourceTexture:make(f, W, H, 1) histogram:b histogramOffset:n > 1 ? 256 : 0], finish(c);
        NSUInteger parts = channels(f) == 1 ? 1 : info.histogramForAlpha ? 4 : 3;
        printf("histogram %d, %lu\n", n, [k histogramSizeForSourceFormat:f]), counts(b, n > 1 ? 256 : 0, info.numberOfHistogramEntries, parts + (parts == 3));
    }
    info = (MPSImageHistogramInfo){16, YES, {0, 0.25f, 0, 0}, {1, 1, 0.5f, 1}};
    {
        /* (With a clip, macOS still takes the smallest and largest of the whole picture.) */
        MPSImageNormalizedHistogram *m = [[MPSImageNormalizedHistogram alloc] initWithDevice:dev histogramInfo:&info];
        printf("--- normalized: zero %d\n", m.zeroHistogram), archive(m);
        for (int i = 0; i < 2048; i++) ((uint32_t *)b.contents)[i] = 77;
        id<MTLTexture> ends = make(MTLPixelFormatRGBA32Float, 2, 1, 0);
        id<MTLCommandBuffer> c = [queue commandBuffer];
        [m encodeToCommandBuffer:c sourceTexture:make(MTLPixelFormatRGBA32Float, W, H, 1) minmaxTexture:ends histogram:b histogramOffset:0], finish(c), show(ends), counts(b, 0, 16, 4);
    }
    /* (With more bins, or another range than 0 to 1, macOS gives something else each time.) */
    for (int n = 0; n < 4; n++) {
        MTLPixelFormat f = n & 1 ? MTLPixelFormatRGBA8Unorm : MTLPixelFormatRGBA32Float;
        info = (MPSImageHistogramInfo){256, n > 1, {0, 0, 0, 0}, {1, 1, 1, 1}};
        id<MTLTexture> t = filled(f, W, H, 1, ^float(NSUInteger x, NSUInteger y, NSUInteger c) { float v = noise(x, y, c); return f == MTLPixelFormatRGBA8Unorm ? floorf(v * v * 255) : v * v; }), d = make(f, W, H, 0);
        id<MTLCommandBuffer> c = [queue commandBuffer];
        k = [[MPSImageHistogram alloc] initWithDevice:dev histogramInfo:&info];
        [k encodeToCommandBuffer:c sourceTexture:t histogram:b histogramOffset:0];
        MPSImageHistogramEqualization *e = [[MPSImageHistogramEqualization alloc] initWithDevice:dev histogramInfo:&info];
        if (!n) printf("--- equalization\n"), archive(e);
        [e encodeTransformToCommandBuffer:c sourceTexture:t histogram:b histogramOffset:0], [e encodeToCommandBuffer:c sourceTexture:t destinationTexture:d], finish(c);
        printf("equalization %d\n", n), show(t), show(d);
        /* To the histogram of another picture. */
        id<MTLTexture> other = filled(f, W, H, 1, ^float(NSUInteger x, NSUInteger y, NSUInteger p) { float v = 1 - noise(y, x, p) * 0.7f; return f == MTLPixelFormatRGBA8Unorm ? floorf(v * 255) : v; });
        MPSImageHistogramSpecification *s = [[MPSImageHistogramSpecification alloc] initWithDevice:dev histogramInfo:&info];
        if (!n) printf("--- specification\n"), archive(s);
        d = make(f, W, H, 0), c = [queue commandBuffer], [k encodeToCommandBuffer:c sourceTexture:other histogram:b histogramOffset:8192];
        [s encodeTransformToCommandBuffer:c sourceTexture:t sourceHistogram:b sourceHistogramOffset:0 desiredHistogram:b desiredHistogramOffset:8192], [s encodeToCommandBuffer:c sourceTexture:t destinationTexture:d], finish(c);
        printf("specification %d: %s\n", n, alike(t, d, b, info) ? "as it should be" : "off");
    }
}

static void
pyramids(void)
{
    const float own[] = {0.1f, 0.2f, 0.1f, 0, 0.3f, 0.1f, 0.05f, 0.1f, 0.05f};
    NSArray *all = @[[[MPSImageGaussianPyramid alloc] initWithDevice:dev], [[MPSImageGaussianPyramid alloc] initWithDevice:dev centerWeight:0.5f], [[MPSImageGaussianPyramid alloc] initWithDevice:dev kernelWidth:3 kernelHeight:3 weights:own]];
    for (MPSImagePyramid *k in all) {
        printf("--- pyramid %s: %lu %lu, edge %lu\n", object_getClassName(k), k.kernelWidth, k.kernelHeight, k.edgeMode);
        MPSImagePyramid *back = (MPSImagePyramid *)archive(k);
        for (int e = 0; e < 2; e++) {
            id<MTLTexture> t = filled(MTLPixelFormatR32Float, 13, 10, 4, noise);
            id<MTLCommandBuffer> c = [queue commandBuffer];
            back.edgeMode = (MPSImageEdgeMode)e;
            BOOL done = [back encodeToCommandBuffer:c inPlaceTexture:&t fallbackCopyAllocator:nil];
            finish(c), printf("edge %d: %d\n", e, done), levels(t);
        }
    }
    MPSImageLaplacianPyramidSubtract *s = [[MPSImageLaplacianPyramidSubtract alloc] initWithDevice:dev];
    MPSImageLaplacianPyramidAdd *a = [[MPSImageLaplacianPyramidAdd alloc] initWithDevice:dev];
    printf("--- laplacian pyramid: %g %g, %lu %lu, edge %lu\n", s.laplacianBias, s.laplacianScale, s.kernelWidth, s.kernelHeight, s.edgeMode);
    archive(s);
    for (int n = 0; n < 4; n++) {
        if (n == 1) s.laplacianBias = a.laplacianBias = 0.5f, s.laplacianScale = a.laplacianScale = 0.25f;
        s.edgeMode = a.edgeMode = n > 1;
        if (n == 3) s = [[MPSImageLaplacianPyramidSubtract alloc] initWithDevice:dev kernelWidth:3 kernelHeight:3 weights:own];
        id<MTLTexture> t = filled(MTLPixelFormatR32Float, 12, 8, 3, noise), d = filled(MTLPixelFormatR32Float, 12, 8, 3, noise), back = filled(MTLPixelFormatR32Float, 12, 8, 3, noise);
        id<MTLCommandBuffer> c = [queue commandBuffer];
        [all[0] encodeToCommandBuffer:c inPlaceTexture:&t fallbackCopyAllocator:nil];
        [s encodeToCommandBuffer:c sourceTexture:t destinationTexture:d];
        id<MTLBlitCommandEncoder> e = [c blitCommandEncoder];
        [e copyFromTexture:t sourceSlice:0 sourceLevel:2 toTexture:d destinationSlice:0 destinationLevel:2 sliceCount:1 levelCount:1], [e endEncoding];
        [a encodeToCommandBuffer:c sourceTexture:d destinationTexture:back], finish(c);
        printf("laplacian pyramid %d\n", n), levels(d), printf("and back\n"), levels(back);
    }
}

static void
distances(void)
{
    MPSImageEuclideanDistanceTransform *k = [[MPSImageEuclideanDistanceTransform alloc] initWithDevice:dev];
    printf("--- distance: %g, edge %lu\n", k.searchLimitRadius, k.edgeMode);
    archive(k);
    float (^points)(NSUInteger, NSUInteger, NSUInteger) = ^float(NSUInteger x, NSUInteger y, NSUInteger c) { return (x == 3 && y == 2) || (x == 14 && y == 11) || (x == 15 && y == 1) ? 0.5f : 0; };
    for (int n = 0; n < 2; n++) {
        id<MTLTexture> t = filled(MTLPixelFormatR32Float, 19, 13, 1, points), d = filled(MTLPixelFormatR32Float, 19, 13, 1, ^float(NSUInteger x, NSUInteger y, NSUInteger c) { return -7; });
        if (n) k.offset = (MPSOffset){2, 1, 0}, k.searchLimitRadius = 4;
        id<MTLCommandBuffer> c = [queue commandBuffer];
        [k encodeToCommandBuffer:c sourceTexture:t destinationTexture:d], finish(c);
        float v[13 * 19];
        [d getBytes:v bytesPerRow:19 * 4 fromRegion:MTLRegionMake2D(0, 0, 19, 13) mipmapLevel:0];
        for (int i = 0; i < 13 * 19; i++) printf(i % 19 == 18 ? " %s\n" : " %s", v[i] >= k.searchLimitRadius ? "far" : [NSString stringWithFormat:@"%.4g", v[i]].UTF8String);
    }
}

static void
keypoints(void)
{
    const MPSImageKeypointRangeInfo info = {8, 0.75f};
    MPSImageFindKeypoints *k = [[MPSImageFindKeypoints alloc] initWithDevice:dev info:&info];
    printf("--- keypoints: %lu %g, %lu bytes\n", k.keypointRangeInfo.maximumKeypoints, k.keypointRangeInfo.minimumThresholdValue, sizeof(MPSImageKeypointData));
    archive(k);
    id<MTLTexture> t = filled(MTLPixelFormatR8Unorm, 20, 12, 1, ^float(NSUInteger x, NSUInteger y, NSUInteger c) { return (x * 7 + y * 13) % 31 == 5 ? (float)(190 + x + y) : (float)((x * 3 + y) % 150); });
    id<MTLBuffer> n = [dev newBufferWithLength:256 options:MTLResourceStorageModeShared], b = [dev newBufferWithLength:4096 options:MTLResourceStorageModeShared];
    memset(n.contents, 0xff, 256), memset(b.contents, 0xff, 4096);
    const MTLRegion regions[] = {MTLRegionMake2D(0, 0, 10, 12), MTLRegionMake2D(10, 2, 8, 6), MTLRegionMake2D(0, 0, 2, 2)};
    id<MTLCommandBuffer> c = [queue commandBuffer];
    [k encodeToCommandBuffer:c sourceTexture:t regions:regions numberOfRegions:3 keypointCountBuffer:n keypointCountBufferOffset:32 keypointDataBuffer:b keypointDataBufferOffset:64], finish(c);
    const uint32_t *many = (const uint32_t *)((const char *)n.contents + 32);
    const MPSImageKeypointData *found = (const MPSImageKeypointData *)((const char *)b.contents + 64);
    for (int r = 0; r < 3; r++) {
        /* (In any order: put in one.) */
        NSMutableArray *all = [NSMutableArray new];
        for (uint32_t i = 0; i < MIN(many[r], 8u); i++) [all addObject:[NSString stringWithFormat:@"%02d,%02d %.4f", found[r * 8 + i].keypointCoordinate.x, found[r * 8 + i].keypointCoordinate.y, found[r * 8 + i].keypointColorValue]];
        printf("region %d: %u: %s\n", r, many[r], [[all sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@", "].UTF8String);
    }
    /* More than there's room for. */
    const MPSImageKeypointRangeInfo few = {8, 0.3f};
    k = [[MPSImageFindKeypoints alloc] initWithDevice:dev info:&few], c = [queue commandBuffer], memset(b.contents, 0xff, 4096);
    [k encodeToCommandBuffer:c sourceTexture:t regions:regions numberOfRegions:1 keypointCountBuffer:n keypointCountBufferOffset:0 keypointDataBuffer:b keypointDataBufferOffset:0], finish(c);
    printf("too many: %u, %d\n", *(const uint32_t *)n.contents, ((const uint32_t *)b.contents)[16] == 0xffffffff);
}

static void
guided(void)
{
    MPSImageGuidedFilter *k = [[MPSImageGuidedFilter alloc] initWithDevice:dev kernelDiameter:5];
    printf("--- guided: %lu, %g %g %g\n", k.kernelDiameter, k.epsilon, k.reconstructScale, k.reconstructOffset);
    k.epsilon = 0.01f;
    archive(k);
    id<MTLTexture> mask = filled(MTLPixelFormatR32Float, 12, 9, 1, ^float(NSUInteger x, NSUInteger y, NSUInteger c) { return x + y > 9; });
    id<MTLTexture> guide = filled(MTLPixelFormatRGBA32Float, 12, 9, 1, ^float(NSUInteger x, NSUInteger y, NSUInteger c) { return c == 3 ? 1 : (x + y > 9 ? 0.75f : 0.2f) + noise(x, y, c) * 0.2f; });
    id<MTLTexture> many = filled(MTLPixelFormatRGBA32Float, 12, 9, 1, noise), trust = filled(MTLPixelFormatR32Float, 12, 9, 1, ^float(NSUInteger x, NSUInteger y, NSUInteger c) { return x == 5 ? 0 : x == 6 ? 0.5f : 1; });
    for (int n = 0; n < 2; n++) {
        id<MTLTexture> a = make(MTLPixelFormatRGBA32Float, 12, 9, 0), b = make(MTLPixelFormatRGBA32Float, 12, 9, 0), d = make(MTLPixelFormatR32Float, 12, 9, 0), e = make(MTLPixelFormatRGBA32Float, 12, 9, 0);
        id<MTLCommandBuffer> c = [queue commandBuffer];
        if (n) k.reconstructScale = 2, k.reconstructOffset = 0.25f;
        [k encodeRegressionToCommandBuffer:c sourceTexture:mask guidanceTexture:guide weightsTexture:n ? trust : nil destinationCoefficientsTexture:a];
        [k encodeReconstructionToCommandBuffer:c guidanceTexture:guide coefficientsTexture:a destinationTexture:d], finish(c);
        printf("coefficients %d\n", n), show(a), printf("reconstructed\n"), show(d);
        if (n) break;        /* (macOS's weights don't work by channel: alpha, the same everywhere, gets a factor) */
        c = [queue commandBuffer], a = make(MTLPixelFormatRGBA32Float, 12, 9, 0);
        [k encodeRegressionToCommandBuffer:c sourceTexture:many guidanceTexture:guide weightsTexture:n ? trust : nil destinationCoefficientsTextureA:a destinationCoefficientsTextureB:b];
        [k encodeReconstructionToCommandBuffer:c guidanceTexture:guide coefficientsTextureA:a coefficientsTextureB:b destinationTexture:e], finish(c);
        printf("by channel, a\n"), show(a), printf("b\n"), show(b), printf("reconstructed\n"), show(e);
    }
    /* Coefficients smaller than the picture. */
    id<MTLTexture> small = filled(MTLPixelFormatRGBA32Float, 3, 2, 1, noise), d = make(MTLPixelFormatR32Float, 12, 9, 0);
    id<MTLCommandBuffer> c = [queue commandBuffer];
    [k encodeReconstructionToCommandBuffer:c guidanceTexture:guide coefficientsTexture:small destinationTexture:d], finish(c), printf("enlarged\n"), show(d);
}

static void
edges(void)
{
    MPSImageCanny *k = [[MPSImageCanny alloc] initWithDevice:dev];
    printf("--- canny: sigma %g, thresholds %g %g, fast %d, gray %g %g %g, edge %lu\n", k.sigma, k.lowThreshold, k.highThreshold, k.useFastMode, k.colorTransform[0], k.colorTransform[1], k.colorTransform[2], k.edgeMode);
    archive(k);
    k.edgeMode = MPSImageEdgeModeClamp;
    float (^disc)(NSUInteger, NSUInteger, NSUInteger) = ^float(NSUInteger x, NSUInteger y, NSUInteger c) { 
        /* Black all around, as macOS has its own mind about edges of the picture. A disc, a bright and a faint square, and one that fades. */
        float a = (float)x - 12, b = (float)y - 12;
        return a * a + b * b < 40 ? 0.9f : x > 22 && x < 30 && y > 4 && y < 10 ? (x == 23 || x == 29 || y == 5 || y == 9 ? 0.4f : 0.8f) : x > 22 && x < 30 && y > 12 && y < 20 ? 0.25f - 0.025f * (float)(y - 13) + (y < 15 ? 0.3f : 0) : 0;
    };
    for (int n = 0; n < 4; n++) {
        const float gray[] = {0.5f, 0.25f, 0.25f};
        if (n == 2) k = [[MPSImageCanny alloc] initWithDevice:dev linearToGrayScaleTransform:gray sigma:1.f], k.edgeMode = MPSImageEdgeModeClamp;
        k.useFastMode = !(n & 1);
        if (n == 3) k.lowThreshold = 0.1f, k.highThreshold = 0.6f;
        id<MTLTexture> t = filled(n == 2 ? MTLPixelFormatRGBA32Float : MTLPixelFormatR32Float, 34, 25, 1, disc), d = make(MTLPixelFormatR32Float, 34, 25, 0);
        id<MTLCommandBuffer> c = [queue commandBuffer];
        [k encodeToCommandBuffer:c sourceTexture:t destinationTexture:d], finish(c), printf("canny %d\n", n);
        float v[34 * 25];
        [d getBytes:v bytesPerRow:34 * 4 fromRegion:MTLRegionMake2D(0, 0, 34, 25) mipmapLevel:0];
        for (int y = 0; y < 25; y++) {
            for (int x = 0; x < 34; x++) printf("%s", v[y * 34 + x] == 0 ? "." : v[y * 34 + x] == 1 ? "#" : "?");
            printf("\n");
        }
    }
}

/* --- lines. macOS's ends are a few pixels off, it writes some lines more than once, and loses others; so this says whether lines known to be there are found. --- */

typedef float (^Shade)(int x, int y);
static float ends[256][4];
static float away(const float *p, const float *l)      /* from a segment */
{
    float dx = l[2] - l[0], dy = l[3] - l[1], t = ((p[0] - l[0]) * dx + (p[1] - l[1]) * dy) / (dx * dx + dy * dy);
    t = t < 0 ? 0 : t > 1 ? 1 : t;
    return hypotf(p[0] - l[0] - t * dx, p[1] - l[1] - t * dy);
}
static unsigned
find(MPSImageEDLines *k, MTLPixelFormat format, Shade shade, unsigned c, NSUInteger offset, unsigned *drawn)
{
    id<MTLTexture> t = filled(format, 128, 96, 1, ^float(NSUInteger x, NSUInteger y, NSUInteger channel) { return channel == c ? shade((int)x, (int)y) : 0.3f; });
    id<MTLTexture> d = drawn ? make(MTLPixelFormatR8Unorm, 128, 96, 0) : nil;
    id<MTLBuffer> b = [dev newBufferWithLength:offset + 4 + 256 * 8 options:0];
    id<MTLCommandBuffer> buffer = [queue commandBuffer];
    [k encodeToCommandBuffer:buffer sourceTexture:t destinationTexture:d endpointBuffer:b endpointOffset:offset], finish(buffer);
    unsigned n;
    memcpy(&n, (char *)b.contents + offset, 4);
    const unsigned short *u = (const unsigned short *)((const char *)b.contents + offset + 4);
    for (unsigned i = 0; i < n * 4 && i < 1024; i++) ends[i / 4][i % 4] = u[i];
    if (drawn) {
        unsigned char v[96 * 128];
        [d getBytes:v bytesPerRow:128 fromRegion:MTLRegionMake2D(0, 0, 128, 96) mipmapLevel:0], *drawn = 0;
        for (int i = 0; i < 96 * 128; i++) *drawn += v[i] == 255;
    }
    return n;
}
/* Which of the lines were found, near each end and nowhere else, and whether there were others. */
static void
judge(const char *what, unsigned n, const float (*real)[4], int count)
{
    unsigned strays = 0;
    printf("%s:", what);
    for (int i = 0; i < count; i++) {
        float first[2] = {real[i][0], real[i][1]}, last[2] = {real[i][2], real[i][3]}, a = 1e9f, b = 1e9f;
        for (unsigned j = 0; j < n; j++) {
            if (away(ends[j], real[i]) > 3 || away(ends[j] + 2, real[i]) > 3) continue;
            for (int e = 0; e < 4; e += 2) a = fminf(a, hypotf(ends[j][e] - first[0], ends[j][e + 1] - first[1])), b = fminf(b, hypotf(ends[j][e] - last[0], ends[j][e + 1] - last[1]));
        }
        printf(" %s", a <= 6 && b <= 6 ? "found" : a == 1e9f ? "missing" : "in part");
    }
    for (unsigned j = 0; j < n; j++) {
        bool known = false;
        for (int i = 0; i < count; i++) known |= away(ends[j], real[i]) <= 3 && away(ends[j] + 2, real[i]) <= 3;
        strays += !known;
    }
    printf("%s\n", strays ? ", and others" : "");
}
static void
lines(void)
{
    MPSImageEDLines *k = [[MPSImageEDLines alloc] initWithDevice:dev gaussianSigma:2 minLineLength:32 maxLines:128 detailRatio:16 gradientThreshold:0.2f lineErrorThreshold:0.05f mergeLocalityThreshold:0.0025f];
    printf("--- lines: sigma %g, length %d, lines %lu, ratio %d, gradient %g, error %g, merge %g, clip %lu %lu\n", k.gaussianSigma, k.minLineLength, k.maxLines, k.detailRatio, k.gradientThreshold, k.lineErrorThreshold,
           k.mergeLocalityThreshold, k.clipRectSource.origin.x, k.clipRectSource.size.width);
    Shade upright = ^float(int x, int y) { return x < 50 ? 0.2f : 0.8f; }, level = ^float(int x, int y) { return y < 40 ? 0.8f : 0.2f; }, slanted = ^float(int x, int y) { return (float)y >= 20 + (float)x * 0.3f ? 0.8f : 0.2f; };
    Shade diagonal = ^float(int x, int y) { return x > y ? 0.8f : 0.2f; }, bar = ^float(int x, int y) { return x > 61 && x < 67 ? 0.9f : 0.1f; }, corner = ^float(int x, int y) { return x < 64 && y > 40 ? 0.8f : 0.1f; };
    unsigned drawn = 0, n;
    n = find(k, MTLPixelFormatR32Float, upright, 0, 0, &drawn), judge("upright", n, (const float[][4]){{49.5f, 0, 49.5f, 95}}, 1), printf("  drawn %d\n", drawn >= 96);
    n = find(k, MTLPixelFormatR32Float, level, 0, 32, &drawn), judge("level", n, (const float[][4]){{0, 39.5f, 127, 39.5f}}, 1), printf("  drawn %d\n", drawn >= 128);
    n = find(k, MTLPixelFormatR32Float, slanted, 0, 0, NULL), judge("slanted", n, (const float[][4]){{0, 20, 127, 58}}, 1);
    n = find(k, MTLPixelFormatR32Float, diagonal, 0, 0, NULL), judge("diagonal", n, (const float[][4]){{0, 0, 95, 95}}, 1);
    n = find(k, MTLPixelFormatR32Float, bar, 0, 0, NULL), judge("bar", n, (const float[][4]){{61.5f, 0, 61.5f, 95}, {66.5f, 0, 66.5f, 95}}, 2);
    n = find(k, MTLPixelFormatR32Float, corner, 0, 0, NULL), judge("corner", n, (const float[][4]){{63.5f, 40, 63.5f, 95}, {0, 40, 63.5f, 40}}, 2);
    k.minLineLength = 59, n = find(k, MTLPixelFormatR32Float, corner, 0, 0, NULL), judge("the longer", n, (const float[][4]){{0, 40, 63.5f, 40}}, 1);
    k.minLineLength = 100, n = find(k, MTLPixelFormatR32Float, corner, 0, 0, &drawn), printf("neither: %u, drawn %d\n", n, drawn > 100);
    k.minLineLength = 32, n = find(k, MTLPixelFormatR32Float, ^float(int x, int y) { return 0.5f; }, 0, 0, &drawn), printf("nothing: %u, drawn %u\n", n, drawn);
    /* The threshold is of the steepest colour's gradient, after the blur: 1.5 times the step. */
    for (unsigned c = 0; c < 3; c++)
        for (int above = 0; above < 2; above++)
            n = find(k, MTLPixelFormatRGBA32Float, ^float(int x, int y) { return x < 64 ? 0.3f : 0.3f + (above ? 0.145f : 0.12f); }, c, 0, NULL), printf("colour %u, %s: %d\n", c, above ? "above" : "below", n > 0);
    k.gradientThreshold = 0.4f, n = find(k, MTLPixelFormatR32Float, ^float(int x, int y) { return x < 64 ? 0.3f : 0.54f; }, 0, 0, NULL), printf("a higher threshold: %u\n", n);
    if (![dev.name isEqual:@"Finch Software Renderer"]) return;
    /* What macOS loses or has otherwise (docs/design/METAL.md): only what's wrong is printed. */
#define WRONG(ok) if (!(ok)) printf("WRONG: %s\n", #ok)
    k = [[MPSImageEDLines alloc] initWithDevice:dev];
    WRONG(k.gaussianSigma == 2 && k.minLineLength == 32 && k.maxLines == 256 && k.detailRatio == 32);
    for (int ratio = 1; ratio <= 32; ratio *= 2) {
        k.detailRatio = (unsigned short)ratio;
        WRONG(find(k, MTLPixelFormatR32Float, upright, 0, 0, &drawn) == 1 && drawn == 96);
        WRONG(find(k, MTLPixelFormatR32Float, diagonal, 0, 0, NULL) == 1);
        WRONG(find(k, MTLPixelFormatR32Float, ^float(int x, int y) { return x >= 32 && x < 96 && y >= 24 && y < 72 ? 0.8f : 0.2f; }, 0, 0, NULL) == 4);
        float around = 0;
        for (int i = 0; i < 4; i++) around += hypotf(ends[i][0] - ends[i][2], ends[i][1] - ends[i][3]);
        WRONG(around > 204 && around < 224);
        WRONG(find(k, MTLPixelFormatR32Float, ^float(int x, int y) { return (x - 64) * (x - 64) + (y - 48) * (y - 48) < 900 ? 0.8f : 0.2f; }, 0, 0, &drawn) == 0 && drawn > 160);
    }
    k.maxLines = 2;
    WRONG(find(k, MTLPixelFormatR32Float, ^float(int x, int y) { return x >= 32 && x < 96 && y >= 24 && y < 72 ? 0.8f : 0.2f; }, 0, 0, NULL) == 2);
    k.clipRectSource = MTLRegionMake2D(20, 10, 80, 70);
    k.label = @"clipped";
    NSData *data = [NSKeyedArchiver archivedDataWithRootObject:k requiringSecureCoding:YES error:nil];
    MPSImageEDLines *same[] = {k, [k copy], [MPSKeyedUnarchiver unarchivedObjectOfClass:MPSImageEDLines.class fromData:data device:dev error:nil]};
    for (int i = 0; i < 3; i++) {
        n = find(same[i], MTLPixelFormatR32Float, upright, 0, 0, &drawn);
        WRONG(n == 1 && drawn == 70 && ends[0][0] == ends[0][2] && (ends[0][0] == 49 || ends[0][0] == 50) && fminf(ends[0][1], ends[0][3]) == 10 && fmaxf(ends[0][1], ends[0][3]) == 79);
        WRONG(same[i].maxLines == 2 && same[i].detailRatio == 32 && same[i].mergeLocalityThreshold == 0.0025f);
    }
    k.clipRectSource = MTLRegionMake2D(200, 10, 80, 70);
    WRONG(find(k, MTLPixelFormatR32Float, upright, 0, 32, NULL) == 0);
}

static void
copies(void)
{
    for (int n = 0; n < 4; n++) {
        MPSDataLayout layout = n & 1 ? MPSDataLayoutFeatureChannelsxHeightxWidth : MPSDataLayoutHeightxWidthxFeatureChannels;
        MPSImageFeatureChannelFormat kind = n > 1 ? MPSImageFeatureChannelFormatFloat16 : MPSImageFeatureChannelFormatFloat32;
        MPSDataType type = n > 1 ? MPSDataTypeFloat16 : MPSDataTypeFloat32;
        MPSImageCopyToMatrix *k = [[MPSImageCopyToMatrix alloc] initWithDevice:dev dataLayout:layout];
        MPSMatrixCopyToImage *l = [[MPSMatrixCopyToImage alloc] initWithDevice:dev dataLayout:layout];
        if (!n) printf("--- copies: %lu %lu %lu %lu\n", k.destinationMatrixOrigin.x, k.destinationMatrixBatchIndex, l.sourceMatrixOrigin.x, l.sourceMatrixBatchIndex), archive(k), archive(l);
        NSUInteger parts = n & 1 ? 6 : 3, row = 4 * 3 * parts;
        MPSImageDescriptor *d = [MPSImageDescriptor imageDescriptorWithChannelFormat:kind width:4 height:3 featureChannels:parts];
        d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
        NSMutableArray *all = [NSMutableArray new], *out = [NSMutableArray new];
        float v[72], z[72] = {};
        for (int i = 0; i < 2; i++) {
            MPSImage *m = [[MPSImage alloc] initWithDevice:dev imageDescriptor:d], *o = [[MPSImage alloc] initWithDevice:dev imageDescriptor:d];
            __fp16 h[72], y[72] = {};
            for (int j = 0; j < 72; j++) h[j] = (__fp16)(v[j] = (float)(j + 100 * i + 1));
            [m writeBytes:n > 1 ? (void *)h : (void *)v dataLayout:MPSDataLayoutHeightxWidthxFeatureChannels imageIndex:0], [o writeBytes:n > 1 ? (void *)y : (void *)z dataLayout:MPSDataLayoutHeightxWidthxFeatureChannels imageIndex:0];
            [all addObject:m], [out addObject:o];
        }
        MPSMatrixDescriptor *md = [MPSMatrixDescriptor matrixDescriptorWithRows:4 columns:row + 4 matrices:2 rowBytes:(row + 4) * 4 matrixBytes:(row + 4) * 16 dataType:type];
        MPSMatrix *x = [[MPSMatrix alloc] initWithDevice:dev descriptor:md];
        memset(x.data.contents, 0, x.data.length);
        k.destinationMatrixOrigin = l.sourceMatrixOrigin = MTLOriginMake(1, 2, 0), k.destinationMatrixBatchIndex = l.sourceMatrixBatchIndex = 1;
        id<MTLCommandBuffer> c = [queue commandBuffer];
        [k encodeBatchToCommandBuffer:c sourceImages:all destinationMatrix:x], [x synchronizeOnCommandBuffer:c];
        [l encodeBatchToCommandBuffer:c sourceMatrix:x destinationImages:out], finish(c);
        printf("copies %d\n", n);
        for (NSUInteger r = 0; r < 4; r++) {
            printf(" ");
            const void *at = (const char *)x.data.contents + md.matrixBytes + r * md.rowBytes;
            for (NSUInteger i = 0; i < row + 4; i++) printf(" %g", n > 1 ? (float)((const __fp16 *)at)[i] : ((const float *)at)[i]);
            printf("\n");
        }
        for (MPSImage *o in out) {
            float f[72];
            __fp16 h[72];
            [o readBytes:n > 1 ? (void *)h : (void *)f dataLayout:MPSDataLayoutHeightxWidthxFeatureChannels imageIndex:0];
            for (NSUInteger i = 0; i < row; i++) printf(" %g", n > 1 ? (float)h[i] : f[i]);
            printf("\n");
        }
    }
}

int
main(int argc, char **argv)
{
    @autoreleasepool {
        begin();
        const char *only = argc > 1 ? argv[1] : NULL;
#define PART(name) if (!only || !strcmp(only, #name)) name()
        PART(histograms);
        PART(pyramids);
        PART(distances);
        PART(keypoints);
        places = 100;
        PART(guided);
        PART(edges);
        PART(lines);
        PART(copies);
    }
    return 0;
}
