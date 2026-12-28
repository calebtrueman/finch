// SPDX-License-Identifier: MIT OR Apache-2.0
// The filters themselves: what each has to say, and which kernel (MPSImage.metal) does it.
#import "MPSImageFinch.h"

static const float Gray[3] = {0.299f, 0.587f, 0.114f};      /* BT.601 */
static NSData *
floats(const float *v, NSUInteger n)
{
    return [NSData dataWithBytes:v length:n * sizeof(float)];
}

/* --- thresholds --- */

/* (All five are apart in the interface, and one inside.) */
#define THRESHOLD(Name, n, INIT, ...)                                                                                                                           \
    @implementation Name {                                                                                                                                     \
        float _transform[3], _maximumValue;                                                                                                                    \
    }                                                                                                                                                          \
    @synthesize thresholdValue = _thresholdValue;                                                                                                              \
    __VA_ARGS__                                                                                                                                                \
    -(const float *)transform { return _transform; }                                                                                                           \
    INIT                                                                                                                                                       \
    {                                                                                                                                                          \
        if ((self = [super initWithDevice:device])) _thresholdValue = threshold, _maximumValue = maximum, memcpy(_transform, transform ?: Gray, sizeof _transform); \
        return self;                                                                                                                                           \
    }                                                                                                                                                          \
    -(instancetype)initWithCoder : (NSCoder *)c device : (id<MTLDevice>)device                                                                                 \
    {                                                                                                                                                          \
        if ((self = [super initWithCoder:c device:device])) {                                                                                                  \
            _thresholdValue = [c decodeFloatForKey:@"MPSImageThreshold.threshold"], _maximumValue = [c decodeFloatForKey:@"MPSImageThreshold.max"];             \
            _transform[0] = [c decodeFloatForKey:@"MPSImageThreshold.matrixR"], _transform[1] = [c decodeFloatForKey:@"MPSImageThreshold.matrixG"];             \
            _transform[2] = [c decodeFloatForKey:@"MPSImageThreshold.matrixB"];                                                                                \
        }                                                                                                                                                      \
        return self;                                                                                                                                           \
    }                                                                                                                                                          \
    -(void)encodeWithCoder : (NSCoder *)c                                                                                                                      \
    {                                                                                                                                                          \
        [super encodeWithCoder:c];                                                                                                                             \
        [c encodeFloat:_thresholdValue forKey:@"MPSImageThreshold.threshold"], [c encodeFloat:_maximumValue forKey:@"MPSImageThreshold.max"];                   \
        [c encodeFloat:_transform[0] forKey:@"MPSImageThreshold.matrixR"], [c encodeFloat:_transform[1] forKey:@"MPSImageThreshold.matrixG"];                   \
        [c encodeFloat:_transform[2] forKey:@"MPSImageThreshold.matrixB"];                                                                                     \
    }                                                                                                                                                          \
    -(void)filter : (id<MTLCommandBuffer>)buffer from : (id<MTLTexture>)from to : (id<MTLTexture>)to work : (MPSWork)w                                         \
    {                                                                                                                                                          \
        w.op = n, w.a = _thresholdValue, w.high = _maximumValue, w.b = FinchMPSChannels(from.pixelFormat) > 1;                                                 \
        w.gray = (simd_float4){_transform[0], _transform[1], _transform[2], 0};                                                                                \
        [self run:@"threshold" on:buffer textures:@[from, to] work:&w buffers:nil];                                                                            \
    }                                                                                                                                                          \
    @end
#define WITH_MAXIMUM -(instancetype)initWithDevice : (id<MTLDevice>)device thresholdValue : (float)threshold maximumValue : (float)maximum linearGrayColorTransform : (const float *)transform
#define WITHOUT                                                                                                                                                 \
    -(instancetype)initWithDevice : (id<MTLDevice>)device thresholdValue : (float)threshold linearGrayColorTransform : (const float *)transform                \
    {                                                                                                                                                          \
        return [self initWithDevice:device threshold:threshold maximum:0 transform:transform];                                                                 \
    }                                                                                                                                                          \
    -(instancetype)initWithDevice : (id<MTLDevice>)device threshold : (float)threshold maximum : (float)maximum transform : (const float *)transform
THRESHOLD(MPSImageThresholdBinary, 0, WITH_MAXIMUM, @synthesize maximumValue = _maximumValue;)
THRESHOLD(MPSImageThresholdBinaryInverse, 1, WITH_MAXIMUM, @synthesize maximumValue = _maximumValue;)
THRESHOLD(MPSImageThresholdTruncate, 2, WITHOUT)
THRESHOLD(MPSImageThresholdToZero, 3, WITHOUT)
THRESHOLD(MPSImageThresholdToZeroInverse, 4, WITHOUT)

/* --- the largest and smallest around --- */

#define SIZE_FROM(c, prefix) _kernelWidth = (NSUInteger)[c decodeIntegerForKey:@prefix ".kernelWidth"], _kernelHeight = (NSUInteger)[c decodeIntegerForKey:@prefix ".kernelHeight"]
#define SIZE_TO(c, prefix) [c encodeInteger:(NSInteger)_kernelWidth forKey:@prefix ".kernelWidth"], [c encodeInteger:(NSInteger)_kernelHeight forKey:@prefix ".kernelHeight"]
#define REACH -(MPSOffset)reach { return (MPSOffset){(NSInteger)_kernelWidth / 2, (NSInteger)_kernelHeight / 2, 0}; }
#define ODD MPSRequire(width & 1 && height & 1, "kernelWidth (%lu) and kernelHeight (%lu) must be odd", width, height)

@implementation MPSImageAreaMax
@synthesize kernelWidth = _kernelWidth, kernelHeight = _kernelHeight;
- (instancetype)initWithDevice:(id<MTLDevice>)device kernelWidth:(NSUInteger)width kernelHeight:(NSUInteger)height
{
    ODD;
    if ((self = [super initWithDevice:device])) _kernelWidth = width, _kernelHeight = height;
    return self;
}
- (instancetype)initWithCoder:(NSCoder *)c device:(id<MTLDevice>)device
{
    if ((self = [super initWithCoder:c device:device])) SIZE_FROM(c, "MPSMinMax");
    return self;
}
- (void)encodeWithCoder:(NSCoder *)c { [super encodeWithCoder:c], SIZE_TO(c, "MPSMinMax"); }
REACH
- (void)filter:(id<MTLCommandBuffer>)buffer from:(id<MTLTexture>)from to:(id<MTLTexture>)to work:(MPSWork)w
{
    w.first.clamps = 1, w.op = [self isKindOfClass:MPSImageAreaMin.class], w.radius = (int)_kernelWidth / 2, w.radius2 = (int)_kernelHeight / 2;
    [self twice:@"area" on:buffer from:from to:to work:w rows:nil columns:nil];
}
@end
@implementation MPSImageAreaMin
@end

@implementation MPSImageDilate {
    NSData *_values;
}
@synthesize kernelWidth = _kernelWidth, kernelHeight = _kernelHeight;
- (instancetype)initWithDevice:(id<MTLDevice>)device kernelWidth:(NSUInteger)width kernelHeight:(NSUInteger)height values:(const float *)values
{
    ODD;
    if ((self = [super initWithDevice:device])) _kernelWidth = width, _kernelHeight = height, _values = floats(values, width * height);
    return self;
}
/* (These, unlike a convolution's, are kept most significant byte first.) */
static NSData *
swapped(NSData *d)
{
    NSMutableData *m = [d mutableCopy];
    uint32_t *v = m.mutableBytes;
    for (NSUInteger i = 0; i < m.length / 4; i++) v[i] = CFSwapInt32(v[i]);
    return [m copy];
}
- (instancetype)initWithCoder:(NSCoder *)c device:(id<MTLDevice>)device
{
    if ((self = [super initWithCoder:c device:device])) {
        SIZE_FROM(c, "MPSDilateErode"), _values = swapped([c decodeObjectOfClass:NSData.class forKey:@"MPSDilateErode.kernel"]);
        if (_values.length != _kernelWidth * _kernelHeight * 4) return nil;
    }
    return self;
}
- (void)encodeWithCoder:(NSCoder *)c { [super encodeWithCoder:c], SIZE_TO(c, "MPSDilateErode"), [c encodeObject:swapped(_values) forKey:@"MPSDilateErode.kernel"]; }
REACH
- (void)filter:(id<MTLCommandBuffer>)buffer from:(id<MTLTexture>)from to:(id<MTLTexture>)to work:(MPSWork)w
{
    w.first.clamps = 1, w.op = [self isKindOfClass:MPSImageErode.class], w.radius = (int)_kernelWidth / 2, w.radius2 = (int)_kernelHeight / 2;
    [self run:@"probe" on:buffer textures:@[from, to] work:&w buffers:@[_values]];
}
@end
@implementation MPSImageErode
@end

/* --- weighted sums --- */

@implementation MPSImageConvolution {
    NSData *_weights;
}
@synthesize kernelWidth = _kernelWidth, kernelHeight = _kernelHeight, bias = _bias;
- (instancetype)initWithDevice:(id<MTLDevice>)device kernelWidth:(NSUInteger)width kernelHeight:(NSUInteger)height weights:(const float *)weights
{
    ODD;
    if ((self = [super initWithDevice:device])) _kernelWidth = width, _kernelHeight = height, _weights = floats(weights, width * height);
    return self;
}
- (instancetype)initWithCoder:(NSCoder *)c device:(id<MTLDevice>)device
{
    if ((self = [super initWithCoder:c device:device])) {
        SIZE_FROM(c, "MPSConvolution"), _bias = [c decodeFloatForKey:@"MPSConvolution.bias"], _weights = [c decodeObjectOfClass:NSData.class forKey:@"MPSConvolution.kernelWeights"];
        if (_weights.length != _kernelWidth * _kernelHeight * 4) return nil;
    }
    return self;
}
- (void)encodeWithCoder:(NSCoder *)c
{
    [super encodeWithCoder:c], SIZE_TO(c, "MPSConvolution"), [c encodeFloat:_bias forKey:@"MPSConvolution.bias"], [c encodeObject:_weights forKey:@"MPSConvolution.kernelWeights"];
}
REACH
- (void)filter:(id<MTLCommandBuffer>)buffer from:(id<MTLTexture>)from to:(id<MTLTexture>)to work:(MPSWork)w
{
    w.radius = (int)_kernelWidth / 2, w.radius2 = (int)_kernelHeight / 2, w.a = _bias;
    [self run:@"convolution" on:buffer textures:@[from, to] work:&w buffers:@[_weights]];
}
@end

@implementation MPSImageLaplacian
@synthesize bias = _bias;
- (instancetype)initWithCoder:(NSCoder *)c device:(id<MTLDevice>)device
{
    if ((self = [super initWithCoder:c device:device])) _bias = [c decodeFloatForKey:@"MPSImageLaplacian.bias"];
    return self;
}
- (void)encodeWithCoder:(NSCoder *)c { [super encodeWithCoder:c], [c encodeFloat:_bias forKey:@"MPSImageLaplacian.bias"]; }
/* (Its source region is the pixels themselves, as macOS's.) */
- (void)filter:(id<MTLCommandBuffer>)buffer from:(id<MTLTexture>)from to:(id<MTLTexture>)to work:(MPSWork)w
{
    static const float weights[] = {0, 1, 0, 1, -4, 1, 0, 1, 0};
    w.radius = w.radius2 = 1, w.a = _bias;
    [self run:@"convolution" on:buffer textures:@[from, to] work:&w buffers:@[floats(weights, 9)]];
}
@end

/* The weights of a line of a box or a tent: all the same, or up to the middle and down again. */
static NSData *
line(NSUInteger n, BOOL tent)
{
    NSMutableData *d = [NSMutableData dataWithLength:n * 4];
    float *v = d.mutableBytes, sum = 0;
    for (NSUInteger i = 0; i < n; i++) sum += v[i] = tent ? (float)MIN(i + 1, n - i) : 1;
    for (NSUInteger i = 0; i < n; i++) v[i] /= sum;
    return d;
}
@implementation MPSImageBox
@synthesize kernelWidth = _kernelWidth, kernelHeight = _kernelHeight;
- (instancetype)initWithDevice:(id<MTLDevice>)device kernelWidth:(NSUInteger)width kernelHeight:(NSUInteger)height
{
    ODD;
    if ((self = [super initWithDevice:device])) _kernelWidth = width, _kernelHeight = height;
    return self;
}
- (instancetype)initWithCoder:(NSCoder *)c device:(id<MTLDevice>)device
{
    if ((self = [super initWithCoder:c device:device])) SIZE_FROM(c, "MPSBoxTent");
    return self;
}
- (void)encodeWithCoder:(NSCoder *)c { [super encodeWithCoder:c], SIZE_TO(c, "MPSBoxTent"); }
- (BOOL)worksInPlace { return _kernelWidth > 1 && _kernelHeight > 1; }
REACH
- (void)filter:(id<MTLCommandBuffer>)buffer from:(id<MTLTexture>)from to:(id<MTLTexture>)to work:(MPSWork)w
{
    BOOL tent = [self isKindOfClass:MPSImageTent.class];
    w.radius = (int)_kernelWidth / 2, w.radius2 = (int)_kernelHeight / 2;
    [self twice:@"convolution" on:buffer from:from to:to work:w rows:@[line(_kernelWidth, tent)] columns:@[line(_kernelHeight, tent)]];
}
@end
@implementation MPSImageTent
@end

/* The weight of a pixel is the Gaussian over all of it, and with a sigma below 1 that at its middle, as macOS's are. (Those are put together from smaller filters and come within a few thousandths of it.) */
static double
bell(int i, double sigma)
{
    if (!i && !sigma) return 1;
    return sigma < 1 ? exp(-i * i / (2 * sigma * sigma)) : erf((i + 0.5) / (sigma * M_SQRT2)) - erf((i - 0.5) / (sigma * M_SQRT2));
}
@implementation MPSImageGaussianBlur
@synthesize sigma = _sigma;
- (instancetype)initWithDevice:(id<MTLDevice>)device sigma:(float)sigma
{
    MPSRequire(sigma >= 0, "sigma may not be negative");
    if ((self = [super initWithDevice:device])) _sigma = sigma;
    return self;
}
- (instancetype)initWithCoder:(NSCoder *)c device:(id<MTLDevice>)device
{
    if ((self = [super initWithCoder:c device:device])) _sigma = [c decodeFloatForKey:@"MPSGaussianBlur.sigma"];
    return self;
}
- (void)encodeWithCoder:(NSCoder *)c { [super encodeWithCoder:c], [c encodeFloat:_sigma forKey:@"MPSGaussianBlur.sigma"]; }
- (BOOL)worksInPlace { return _sigma > 0; }
- (MPSOffset)reach
{
    NSInteger n = (NSInteger)ceilf(4 * _sigma);
    return (MPSOffset){n, n, 0};
}
- (void)filter:(id<MTLCommandBuffer>)buffer from:(id<MTLTexture>)from to:(id<MTLTexture>)to work:(MPSWork)w
{
    int n = w.radius = w.radius2 = (int)self.reach.x;
    NSMutableData *d = [NSMutableData dataWithLength:(NSUInteger)(2 * n + 1) * 4];
    float *v = d.mutableBytes;
    double sum = 0;
    for (int i = -n; i <= n; i++) sum += bell(i, _sigma);
    for (int i = -n; i <= n; i++) v[i + n] = (float)(bell(i, _sigma) / sum);
    [self twice:@"convolution" on:buffer from:from to:to work:w rows:@[d] columns:@[d]];
}
@end

@implementation MPSImageSobel {
    float _transform[3];
}
- (const float *)colorTransform { return _transform; }
- (instancetype)initWithDevice:(id<MTLDevice>)device { return [self initWithDevice:device linearGrayColorTransform:Gray]; }
- (instancetype)initWithDevice:(id<MTLDevice>)device linearGrayColorTransform:(const float *)transform
{
    if ((self = [super initWithDevice:device])) memcpy(_transform, transform ?: Gray, sizeof _transform);
    return self;
}
- (instancetype)initWithCoder:(NSCoder *)c device:(id<MTLDevice>)device
{
    if ((self = [super initWithCoder:c device:device]))
        _transform[0] = [c decodeFloatForKey:@"MPSImageSobel.transformR"], _transform[1] = [c decodeFloatForKey:@"MPSImageSobel.transformG"], _transform[2] = [c decodeFloatForKey:@"MPSImageSobel.transformB"];
    return self;
}
- (void)encodeWithCoder:(NSCoder *)c
{
    [super encodeWithCoder:c];
    [c encodeFloat:_transform[0] forKey:@"MPSImageSobel.transformR"], [c encodeFloat:_transform[1] forKey:@"MPSImageSobel.transformG"], [c encodeFloat:_transform[2] forKey:@"MPSImageSobel.transformB"];
}
- (MPSOffset)reach { return (MPSOffset){1, 1, 0}; }
- (void)filter:(id<MTLCommandBuffer>)buffer from:(id<MTLTexture>)from to:(id<MTLTexture>)to work:(MPSWork)w
{
    w.b = FinchMPSChannels(to.pixelFormat) == 1 && FinchMPSChannels(from.pixelFormat) > 1, w.gray = (simd_float4){_transform[0], _transform[1], _transform[2], 0};
    [self run:@"sobel" on:buffer textures:@[from, to] work:&w buffers:nil];
}
@end

@implementation MPSImageMedian
@synthesize kernelDiameter = _kernelDiameter;
+ (NSUInteger)minKernelDiameter { return 3; }
+ (NSUInteger)maxKernelDiameter { return 127; }
- (instancetype)initWithDevice:(id<MTLDevice>)device kernelDiameter:(NSUInteger)n
{
    MPSRequire(n & 1 && n >= 3 && n <= 127, "kernelDiameter (%lu) must be odd and from 3 to 127", n);
    if ((self = [super initWithDevice:device])) _kernelDiameter = n;
    return self;
}
- (instancetype)initWithCoder:(NSCoder *)c device:(id<MTLDevice>)device
{
    if ((self = [super initWithCoder:c device:device])) _kernelDiameter = (NSUInteger)[c decodeIntegerForKey:@"MPSImageMedian.kernelDiameter"];
    return self;
}
- (void)encodeWithCoder:(NSCoder *)c { [super encodeWithCoder:c], [c encodeInteger:(NSInteger)_kernelDiameter forKey:@"MPSImageMedian.kernelDiameter"]; }
- (MPSOffset)reach { return (MPSOffset){(NSInteger)_kernelDiameter / 2, (NSInteger)_kernelDiameter / 2, 0}; }
- (void)filter:(id<MTLCommandBuffer>)buffer from:(id<MTLTexture>)from to:(id<MTLTexture>)to work:(MPSWork)w
{
    w.radius = (int)_kernelDiameter / 2, w.b = FinchMPSChannels(from.pixelFormat) == 4;
    [self run:@"median" on:buffer textures:@[from, to] work:&w buffers:nil];
}
@end

/* --- the whole image --- */

@implementation MPSImageTranspose
- (void)filter:(id<MTLCommandBuffer>)buffer from:(id<MTLTexture>)from to:(id<MTLTexture>)to work:(MPSWork)w { [self run:@"transpose" on:buffer textures:@[from, to] work:&w buffers:nil]; }
@end

static void
integral(MPSUnaryImageKernel *k, id<MTLCommandBuffer> buffer, id<MTLTexture> from, id<MTLTexture> to, MPSWork w, BOOL squares)
{
    id<MTLTexture> between = FinchMPSBetween(buffer, w.size.x, w.size.y);
    MPSWork first = w;
    first.op = squares, first.origin = (simd_uint2){0, 0}, first.along = (simd_int2){1, 0}, w.along = (simd_int2){0, 1}, w.first = (MPSLook){};
    [k run:@"sums" on:buffer textures:@[from, between] work:&first buffers:nil sampler:nil threads:MTLSizeMake(w.size.y, 1, 1)];
    [k run:@"sums" on:buffer textures:@[between, to] work:&w buffers:nil sampler:nil threads:MTLSizeMake(w.size.x, 1, 1)];
    FinchMPSDone(buffer, between);
}
@implementation MPSImageIntegral
- (void)filter:(id<MTLCommandBuffer>)buffer from:(id<MTLTexture>)from to:(id<MTLTexture>)to work:(MPSWork)w { integral(self, buffer, from, to, w, NO); }
@end
@implementation MPSImageIntegralOfSquares
- (void)filter:(id<MTLCommandBuffer>)buffer from:(id<MTLTexture>)from to:(id<MTLTexture>)to work:(MPSWork)w { integral(self, buffer, from, to, w, YES); }
@end

/* What the statistics and reductions read instead of the offset's: the part of the clip that's in the source. The lines of it are looked through first.
 * A reduction has as many lines as it writes, from the clip's first on. */
static id<MTLBuffer>
lines(MPSUnaryImageKernel *k, id<MTLCommandBuffer> buffer, id<MTLTexture> from, MTLRegion clip, BOOL rows, NSUInteger count, MPSWork *w)
{
    NSUInteger x = MIN(clip.origin.x, from.width), y = MIN(clip.origin.y, from.height), across = MIN(clip.size.width, from.width - x), down = MIN(clip.size.height, from.height - y);
    MPSRequire(across && down, "clipRectSource has no pixel of the source");
    if (count && rows) down = count;
    else if (count) across = count;
    MPSWork l = {.first.offset = {(int)x, (int)y}, .size = {(unsigned)across, (unsigned)down}, .along = {rows, !rows}};
    id<MTLBuffer> all = [[FinchMPSPool poolOf:buffer] bufferOfLength:(rows ? down : across) * 64];
    [k run:@"lines" on:buffer textures:@[from] work:&l buffers:@[all] sampler:nil threads:MTLSizeMake(rows ? down : across, 1, 1)];
    w->size = l.size;
    return all;
}

#define STATISTICS(Name, n)                                                                                                                                     \
    @implementation Name                                                                                                                                       \
    @synthesize clipRectSource = _clipRectSource;                                                                                                              \
    -(instancetype)initWithDevice : (id<MTLDevice>)device                                                                                                      \
    {                                                                                                                                                          \
        if ((self = [super initWithDevice:device])) _clipRectSource = MPSRectNoClip;                                                                           \
        return self;                                                                                                                                           \
    }                                                                                                                                                          \
    -(instancetype)initWithCoder : (NSCoder *)c device : (id<MTLDevice>)device                                                                                 \
    {                                                                                                                                                          \
        if ((self = [super initWithCoder:c device:device])) _clipRectSource = FinchMPSRegionFrom(c, @"MPSImageStatistics.clipRectSource");                      \
        return self;                                                                                                                                           \
    }                                                                                                                                                          \
    -(void)encodeWithCoder : (NSCoder *)c { [super encodeWithCoder:c], FinchMPSRegionTo(c, @"MPSImageStatistics.clipRectSource", _clipRectSource); }             \
    -(void)filter : (id<MTLCommandBuffer>)buffer from : (id<MTLTexture>)from to : (id<MTLTexture>)to work : (MPSWork)w                                         \
    {                                                                                                                                                          \
        NSUInteger pixels = MIN(w.size.x, n == 2 ? 1u : 2u);                                                                                                   \
        id<MTLBuffer> all = lines(self, buffer, from, _clipRectSource, YES, 0, &w);                                                                               \
        w.op = n;                                                                                                                                              \
        [self run:@"statistics" on:buffer textures:@[to] work:&w buffers:@[all] sampler:nil threads:MTLSizeMake(pixels, 1, 1)];                                \
        FinchMPSDone(buffer, all);                                                                                                                             \
    }                                                                                                                                                          \
    @end
STATISTICS(MPSImageStatisticsMinAndMax, 0)
STATISTICS(MPSImageStatisticsMeanAndVariance, 1)
STATISTICS(MPSImageStatisticsMean, 2)

/* The operation: what is made of each line (smallest, largest, mean, sum) times 2, and 1 for columns. */
@implementation MPSImageReduceUnary {
    int _operation;
}
@synthesize clipRectSource = _clipRectSource;
- (instancetype)initWithDevice:(id<MTLDevice>)device operation:(int)operation
{
    if ((self = [super initWithDevice:device])) _clipRectSource = MPSRectNoClip, _operation = operation;
    return self;
}
- (instancetype)initWithCoder:(NSCoder *)c device:(id<MTLDevice>)device
{
    if ((self = [super initWithCoder:c device:device])) _clipRectSource = FinchMPSRegionFrom(c, @"MPSImageReduce.clipRectSource"), _operation = [c decodeIntForKey:@"MPSImageReduce.reduceOp"];
    return self;
}
- (void)encodeWithCoder:(NSCoder *)c
{
    [super encodeWithCoder:c], FinchMPSRegionTo(c, @"MPSImageReduce.clipRectSource", _clipRectSource), [c encodeInt:_operation forKey:@"MPSImageReduce.reduceOp"];
}
- (void)filter:(id<MTLCommandBuffer>)buffer from:(id<MTLTexture>)from to:(id<MTLTexture>)to work:(MPSWork)w
{
    BOOL rows = !(_operation & 1);
    NSUInteger room = rows ? w.size.y : w.size.x;
    id<MTLBuffer> all = lines(self, buffer, from, _clipRectSource, rows, room, &w);
    w.op = _operation >> 1, w.a = rows ? w.size.x : w.size.y, w.along = (simd_int2){!rows, rows};
    [self run:@"reduced" on:buffer textures:@[to] work:&w buffers:@[all] sampler:nil threads:MTLSizeMake(room, 1, 1)];
    FinchMPSDone(buffer, all);
}
@end
#define REDUCE(Name, n) \
    @implementation Name \
    -(instancetype)initWithDevice : (id<MTLDevice>)device { return [super initWithDevice:device operation:n]; } \
    @end
REDUCE(MPSImageReduceRowMin, 0)
REDUCE(MPSImageReduceColumnMin, 1)
REDUCE(MPSImageReduceRowMax, 2)
REDUCE(MPSImageReduceColumnMax, 3)
REDUCE(MPSImageReduceRowMean, 4)
REDUCE(MPSImageReduceColumnMean, 5)
REDUCE(MPSImageReduceRowSum, 6)
REDUCE(MPSImageReduceColumnSum, 7)

/* --- other sizes --- */

@implementation MPSImageScale {
    MPSScaleTransform _transform;
    BOOL _has;
}
- (instancetype)initWithDevice:(id<MTLDevice>)device { return [super initWithDevice:device]; }
- (const MPSScaleTransform *)scaleTransform { return _has ? &_transform : NULL; }
- (void)setScaleTransform:(const MPSScaleTransform *)t
{
    if ((_has = t != NULL)) _transform = *t;
}
- (instancetype)initWithCoder:(NSCoder *)c device:(id<MTLDevice>)device
{
    if ((self = [super initWithCoder:c device:device]) && (_has = [c containsValueForKey:@"MPSImageScaleScaleX"]))
        _transform = (MPSScaleTransform){[c decodeDoubleForKey:@"MPSImageScaleScaleX"], [c decodeDoubleForKey:@"MPSImageScaleScaleY"], [c decodeDoubleForKey:@"MPSImageScaleTranslateX"], [c decodeDoubleForKey:@"MPSImageScaleTranslateY"]};
    return self;
}
- (void)encodeWithCoder:(NSCoder *)c
{
    [super encodeWithCoder:c];
    if (!_has) return;
    [c encodeDouble:_transform.scaleX forKey:@"MPSImageScaleScaleX"], [c encodeDouble:_transform.scaleY forKey:@"MPSImageScaleScaleY"];
    [c encodeDouble:_transform.translateX forKey:@"MPSImageScaleTranslateX"], [c encodeDouble:_transform.translateY forKey:@"MPSImageScaleTranslateY"];
}
/* Without a transform the source fills the destination. Either way it begins at the clip's origin. */
- (MPSScaleTransform)from:(id<MTLTexture>)from to:(id<MTLTexture>)to
{
    return _has ? _transform : (MPSScaleTransform){(double)to.width / from.width, (double)to.height / from.height, 0, 0};
}
- (MPSRegion)sourceRegionForDestinationSize:(MTLSize)size
{
    MPSRequire(_has, "the source region is not known without a scaleTransform");
    MTLRegion r = FinchMPSWithin(self.clipRect, size);
    const double n[2] = {r.size.width, r.size.height}, scale[2] = {_transform.scaleX, _transform.scaleY}, moved[2] = {_transform.translateX, _transform.translateY};
    double low[2], high[2];
    for (int i = 0; i < 2; i++) {
        double reach = [self reachAt:scale[i]], end = (n[i] - 0.5 - moved[i]) / scale[i] + reach;
        low[i] = floor((0.5 - moved[i]) / scale[i] - reach), high[i] = reach ? floor(end) : ceil(end);
    }
    return (MPSRegion){{low[0], low[1], self.offset.z}, {high[0] - low[0], high[1] - low[1], r.size.depth}};
}
- (double)reachAt:(double)scale { return 0; }
@end

@implementation MPSImageBilinearScale
- (instancetype)initWithDevice:(id<MTLDevice>)device { return [super initWithDevice:device]; }
- (instancetype)initWithCoder:(NSCoder *)c device:(id<MTLDevice>)device { return [super initWithCoder:c device:device]; }
- (void)filter:(id<MTLCommandBuffer>)buffer from:(id<MTLTexture>)from to:(id<MTLTexture>)to work:(MPSWork)w
{
    MPSScaleTransform t = [self from:from to:to];
    MTLSamplerDescriptor *d = [MTLSamplerDescriptor new];
    d.minFilter = d.magFilter = MTLSamplerMinMagFilterLinear;
    d.sAddressMode = d.tAddressMode = self.edgeMode == MPSImageEdgeModeClamp ? MTLSamplerAddressModeClampToEdge : MTLSamplerAddressModeClampToZero;
    w.scale = (simd_float4){(float)(1 / t.scaleX), (float)(1 / t.scaleY), (float)(-t.translateX / t.scaleX + self.offset.x), (float)(-t.translateY / t.scaleY + self.offset.y)};
    [self run:@"bilinear" on:buffer textures:@[from, to] work:&w buffers:nil sampler:[buffer.device newSamplerStateWithDescriptor:d] threads:MTLSizeMake(w.size.x, w.size.y, 1)];
}
@end

@implementation MPSImageLanczosScale
- (instancetype)initWithDevice:(id<MTLDevice>)device { return [super initWithDevice:device]; }
- (instancetype)initWithCoder:(NSCoder *)c device:(id<MTLDevice>)device { return [super initWithCoder:c device:device]; }
/* (Shrinking, the filter grows with the pixels it covers. The offset doesn't count here, on macOS either.) */
- (double)reachAt:(double)scale { return 3 * MAX(1 / scale, 1); }
- (void)filter:(id<MTLCommandBuffer>)buffer from:(id<MTLTexture>)from to:(id<MTLTexture>)to work:(MPSWork)w
{
    MPSScaleTransform t = [self from:from to:to];
    id<MTLTexture> between = FinchMPSBetween(buffer, w.size.x, from.height);
    MPSWork x = w, y = w;
    x.first.offset = (simd_int2){0, 0}, x.origin = (simd_uint2){0, 0}, x.size.y = (unsigned)from.height, x.along = (simd_int2){1, 0};
    x.a = (float)(1 / t.scaleX), x.b = (float)(-t.translateX / t.scaleX), x.c = (float)MAX(1 / t.scaleX, 1);
    y.first.offset = (simd_int2){0, 0}, y.along = (simd_int2){0, 1};
    y.a = (float)(1 / t.scaleY), y.b = (float)(-t.translateY / t.scaleY), y.c = (float)MAX(1 / t.scaleY, 1);
    [self run:@"resample" on:buffer textures:@[from, between] work:&x buffers:nil];
    [self run:@"resample" on:buffer textures:@[between, to] work:&y buffers:nil];
    FinchMPSDone(buffer, between);
}
@end
