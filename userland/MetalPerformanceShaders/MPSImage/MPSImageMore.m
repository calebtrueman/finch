// SPDX-License-Identifier: MIT OR Apache-2.0
// Pyramids, distances, keypoints, the guided filter, Canny's edges, lines, and copies between images and matrices.
#import "MPSImageFinch.h"

/* --- pyramids --- */

@implementation MPSImagePyramid {
@protected
    NSData *_weights;         /* all of them, row by row */
    float _center;
    BOOL _separable;
}
@synthesize kernelWidth = _kernelWidth, kernelHeight = _kernelHeight;
- (instancetype)initWithDevice:(id<MTLDevice>)device { return [self initWithDevice:device centerWeight:0.375f]; }
- (instancetype)initWithDevice:(id<MTLDevice>)device centerWeight:(float)a
{
    const float v[5] = {0.25f - a / 2, 0.25f, a, 0.25f, 0.25f - a / 2};
    float all[25];
    for (int i = 0; i < 25; i++) all[i] = v[i / 5] * v[i % 5];
    if ((self = [self initWithDevice:device kernelWidth:5 kernelHeight:5 weights:all])) _separable = YES, _center = a;
    return self;
}
- (instancetype)initWithDevice:(id<MTLDevice>)device kernelWidth:(NSUInteger)width kernelHeight:(NSUInteger)height weights:(const float *)weights
{
    MPSRequire(width & 1 && height & 1, "kernelWidth (%lu) and kernelHeight (%lu) must be odd", width, height);
    if ((self = [super initWithDevice:device])) _kernelWidth = width, _kernelHeight = height, _weights = [NSData dataWithBytes:weights length:width * height * 4];
    return self;
}
/* The archive has the weights most significant byte first, as whole and as half numbers; a line of each direction when they're a product. */
- (instancetype)initWithCoder:(NSCoder *)c device:(id<MTLDevice>)device
{
    if (!(self = [super initWithCoder:c device:device])) return nil;
    _kernelWidth = (NSUInteger)[c decodeIntegerForKey:@"MPSImagePyramid._fWidth"], _kernelHeight = (NSUInteger)[c decodeIntegerForKey:@"MPSImagePyramid._fHeight"];
    _separable = [c decodeBoolForKey:@"MPSImagePyramid.separable"];
    NSData *kept = [c decodeObjectOfClass:NSData.class forKey:@"MPSImagePyramid.wtArray"];
    if (_kernelWidth > 1 << 15 || _kernelHeight > 1 << 15 || kept.length != (_separable ? _kernelWidth + _kernelHeight : _kernelWidth * _kernelHeight) * 4) return nil;
    const CFSwappedFloat32 *v = kept.bytes;
    NSMutableData *all = [NSMutableData dataWithLength:_kernelWidth * _kernelHeight * 4];
    float *to = all.mutableBytes;
    for (NSUInteger i = 0; i < _kernelWidth * _kernelHeight; i++)
        to[i] = _separable ? CFConvertFloat32SwappedToHost(v[i % _kernelWidth]) * CFConvertFloat32SwappedToHost(v[_kernelWidth + i / _kernelWidth]) : CFConvertFloat32SwappedToHost(v[i]);
    if (_separable) _center = CFConvertFloat32SwappedToHost(v[_kernelWidth / 2]);
    _weights = all;
    return self;
}
- (void)encodeWithCoder:(NSCoder *)c
{
    [super encodeWithCoder:c];
    [c encodeInteger:(NSInteger)_kernelWidth forKey:@"MPSImagePyramid._fWidth"], [c encodeInteger:(NSInteger)_kernelHeight forKey:@"MPSImagePyramid._fHeight"];
    [c encodeBool:_separable forKey:@"MPSImagePyramid.separable"], [c encodeBool:NO forKey:@"MPSImagePyramid.UseBuffers"];
    const float a = _center, product[10] = {0.25f - a / 2, 0.25f, a, 0.25f, 0.25f - a / 2, 0.25f - a / 2, 0.25f, a, 0.25f, 0.25f - a / 2}, *v = _separable ? product : _weights.bytes;
    NSMutableData *whole = [NSMutableData new], *halves = [NSMutableData new];
    for (NSUInteger i = 0; i < (_separable ? 10 : _kernelWidth * _kernelHeight); i++) {
        CFSwappedFloat32 one = CFConvertFloat32HostToSwapped(v[i]);
        union { __fp16 f; uint16_t u; } half = {.f = (__fp16)v[i]};
        half.u = CFSwapInt16HostToBig(half.u);
        [whole appendBytes:&one length:4], [halves appendBytes:&half length:2];
    }
    [c encodeObject:[whole copy] forKey:@"MPSImagePyramid.wtArray"], [c encodeObject:[halves copy] forKey:@"MPSImagePyramid.wtHalfArray"];
}
@end

@implementation MPSImageGaussianPyramid
- (void)encodeToCommandBuffer:(id<MTLCommandBuffer>)buffer sourceTexture:(id<MTLTexture>)from destinationTexture:(id<MTLTexture>)to
{
    MPSRequire(NO, "a Gaussian pyramid is made in place: encodeToCommandBuffer:inPlaceTexture:fallbackCopyAllocator:");
}
- (BOOL)encodeToCommandBuffer:(id<MTLCommandBuffer>)buffer inPlaceTexture:(__strong id<MTLTexture> *)texture fallbackCopyAllocator:(MPSCopyAllocator)allocator
{
    id<MTLTexture> t = *texture;
    MPSRequire(t.usage & MTLTextureUsageShaderWrite && t.usage & MTLTextureUsageShaderRead && t.usage & MTLTextureUsagePixelFormatView, "the texture must have the usages to be read, written and viewed");
    for (NSUInteger s = 0; s < t.arrayLength; s++)
        for (NSUInteger l = 1; l < t.mipmapLevelCount; l++) {
            id<MTLTexture> from = FinchMPSSlice(t, s, l - 1), to = FinchMPSSlice(t, s, l);
            MPSWork w = {.first = FinchMPSLook(from, (MPSOffset){0, 0, 0}, self.edgeMode), .size = {(unsigned)to.width, (unsigned)to.height}, .step = {2, 2}, .radius = (int)self.kernelWidth / 2, .radius2 = (int)self.kernelHeight / 2};
            [self run:@"convolution" on:buffer textures:@[from, to] work:&w buffers:@[_weights]];
        }
    return YES;
}
@end

@implementation MPSImageLaplacianPyramid
@synthesize laplacianBias = _bias, laplacianScale = _scale;
- (instancetype)initWithDevice:(id<MTLDevice>)device kernelWidth:(NSUInteger)width kernelHeight:(NSUInteger)height weights:(const float *)weights
{
    if ((self = [super initWithDevice:device kernelWidth:width kernelHeight:height weights:weights])) _scale = 1;
    return self;
}
- (instancetype)initWithCoder:(NSCoder *)c device:(id<MTLDevice>)device
{
    if ((self = [super initWithCoder:c device:device])) _bias = [c decodeFloatForKey:@"MPSImageLaplacianPyramid.laplacianBias"], _scale = [c decodeFloatForKey:@"MPSImageLaplacianPyramid.laplacianScale"];
    return self;
}
- (BOOL)adds { return [self isKindOfClass:MPSImageLaplacianPyramidAdd.class]; }
- (void)encodeWithCoder:(NSCoder *)c
{
    [super encodeWithCoder:c];
    [c encodeFloat:_bias forKey:@"MPSImageLaplacianPyramid.laplacianBias"], [c encodeFloat:_scale forKey:@"MPSImageLaplacianPyramid.laplacianScale"], [c encodeBool:self.adds forKey:@"MPSImageLaplacianPyramid.isPyramidAdd"];
    const float *v = _weights.bytes;
    for (NSUInteger i = 0; i < _weights.length / 4; i++) [c encodeFloat:v[i] forKey:[NSString stringWithFormat:@"MPSImageLaplacianPyramid.weights%lu", i]];
}
- (BOOL)encodeToCommandBuffer:(id<MTLCommandBuffer>)buffer inPlaceTexture:(__strong id<MTLTexture> *)texture fallbackCopyAllocator:(MPSCopyAllocator)allocator { return NO; }
- (void)encodeToCommandBuffer:(id<MTLCommandBuffer>)buffer sourceTexture:(id<MTLTexture>)from destinationTexture:(id<MTLTexture>)to
{
    BOOL adds = self.adds;
    NSUInteger top = from.mipmapLevelCount - 1;
    MPSRequire(from != to, "the source and the destination may not be the same texture");
    MPSRequire(to.mipmapLevelCount >= top && from.width == to.width && from.height == to.height, "the destination must be as large as the source and have its levels, but for the last");
    /* (Adding goes from the smallest up, as each needs the one before.) */
    for (NSUInteger s = 0; s < from.arrayLength; s++)
        for (NSUInteger n = 0; n < top; n++) {
            NSUInteger l = adds ? top - 1 - n : n;
            id<MTLTexture> one = FinchMPSSlice(from, s, l), small = FinchMPSSlice(adds && l + 1 < top ? to : from, s, l + 1), into = FinchMPSSlice(to, s, l);
            MPSWork w = {.second = FinchMPSLook(small, (MPSOffset){0, 0, 0}, self.edgeMode), .size = {(unsigned)into.width, (unsigned)into.height}, .radius = (int)self.kernelWidth / 2, .radius2 = (int)self.kernelHeight / 2,
                         .op = adds, .a = _scale, .b = _bias};
            [self run:@"between" on:buffer textures:@[one, small, into] work:&w buffers:@[_weights]];
        }
}
@end
@implementation MPSImageLaplacianPyramidSubtract
@end
@implementation MPSImageLaplacianPyramidAdd
@end

/* --- distances --- */

/* Always the exact distance, however far: what a limit allows, larger numbers beyond it, is true of that too. The offset doesn't count, on macOS either. */
@implementation MPSImageEuclideanDistanceTransform
@synthesize searchLimitRadius = _searchLimitRadius;
- (instancetype)initWithDevice:(id<MTLDevice>)device
{
    if ((self = [super initWithDevice:device])) _searchLimitRadius = FLT_MAX;
    return self;
}
- (instancetype)initWithCoder:(NSCoder *)c device:(id<MTLDevice>)device
{
    if ((self = [super initWithCoder:c device:device])) _searchLimitRadius = [c decodeFloatForKey:@"MPSImageDistanceTransform.searchLimitRadius"];
    return self;
}
- (void)encodeWithCoder:(NSCoder *)c { [super encodeWithCoder:c], [c encodeFloat:_searchLimitRadius forKey:@"MPSImageDistanceTransform.searchLimitRadius"]; }
- (void)filter:(id<MTLCommandBuffer>)buffer from:(id<MTLTexture>)from to:(id<MTLTexture>)to work:(MPSWork)w
{
    id<MTLBuffer> columns = [[FinchMPSPool poolOf:buffer] bufferOfLength:from.width * from.height * 4];
    w.radius = 1 << 20;
    [self run:@"apart" on:buffer textures:@[from] work:&w buffers:@[columns] sampler:nil threads:MTLSizeMake(from.width, 1, 1)];
    [self run:@"distances" on:buffer textures:@[from, to] work:&w buffers:@[columns]];
    FinchMPSDone(buffer, columns);
}
@end

/* --- keypoints --- */

@implementation MPSImageFindKeypoints
@synthesize keypointRangeInfo = _keypointRangeInfo;
- (instancetype)initWithDevice:(id<MTLDevice>)device info:(const MPSImageKeypointRangeInfo *)info
{
    if ((self = [super initWithDevice:device])) _keypointRangeInfo = *info;
    return self;
}
- (instancetype)initWithCoder:(NSCoder *)c device:(id<MTLDevice>)device
{
    if ((self = [super initWithCoder:c device:device]))
        _keypointRangeInfo = (MPSImageKeypointRangeInfo){(NSUInteger)[c decodeIntegerForKey:@"MPSImageHistogram.maximumKeypointsEntries"], [c decodeFloatForKey:@"MPSImageHistogram.minimumThresholdValue"]};
    return self;
}
- (void)encodeWithCoder:(NSCoder *)c
{
    [super encodeWithCoder:c];
    [c encodeInteger:(NSInteger)_keypointRangeInfo.maximumKeypoints forKey:@"MPSImageHistogram.maximumKeypointsEntries"], [c encodeFloat:_keypointRangeInfo.minimumThresholdValue forKey:@"MPSImageHistogram.minimumThresholdValue"];
}
- (instancetype)copyWithZone:(NSZone *)zone device:(id<MTLDevice>)device
{
    MPSImageFindKeypoints *k = [[[self class] allocWithZone:zone] initWithDevice:device ?: self.device info:&_keypointRangeInfo];
    k.options = self.options, k.label = self.label;
    return k;
}
- (void)encodeToCommandBuffer:(id<MTLCommandBuffer>)buffer sourceTexture:(id<MTLTexture>)from regions:(const MTLRegion *)regions numberOfRegions:(NSUInteger)count
          keypointCountBuffer:(id<MTLBuffer>)counts keypointCountBufferOffset:(NSUInteger)countsOffset keypointDataBuffer:(id<MTLBuffer>)all keypointDataBufferOffset:(NSUInteger)offset
{
    MPSRequire(from.pixelFormat == MTLPixelFormatR8Unorm, "the source must be MTLPixelFormatR8Unorm");
    MPSRequire(!(countsOffset & 31) && !(offset & 31), "offsets must be multiples of 32");
    NSMutableData *places = [NSMutableData dataWithLength:count * 16];
    simd_int4 *p = places.mutableBytes;
    for (NSUInteger i = 0; i < count; i++) {
        MTLRegion r = FinchMPSWithin(regions[i], MTLSizeMake(from.width, from.height, 1));
        p[i] = (simd_int4){(int)r.origin.x, (int)r.origin.y, (int)r.size.width, (int)r.size.height};
    }
    MPSWork w = {.radius = (int)_keypointRangeInfo.maximumKeypoints, .a = _keypointRangeInfo.minimumThresholdValue};
    FinchMPSRun(self, buffer, @"keypoints", @[from], &w, @[places, [FinchMPSPart of:counts at:countsOffset], [FinchMPSPart of:all at:offset]], nil, MTLSizeMake(count, 1, 1));
}
@end

/* --- the guided filter --- */

@implementation MPSImageGuidedFilter
@synthesize kernelDiameter = _kernelDiameter, epsilon = _epsilon, reconstructScale = _reconstructScale, reconstructOffset = _reconstructOffset;
- (instancetype)initWithDevice:(id<MTLDevice>)device kernelDiameter:(NSUInteger)n
{
    if ((self = [super initWithDevice:device])) _kernelDiameter = n, _reconstructScale = 1;
    return self;
}
- (instancetype)initWithCoder:(NSCoder *)c device:(id<MTLDevice>)device
{
    if ((self = [super initWithCoder:c device:device])) {
        _kernelDiameter = (NSUInteger)[c decodeIntegerForKey:@"MPSGuidedFilter.kernelDiameter"], _epsilon = [c decodeFloatForKey:@"MPSGuidedFilter.epsilon"];
        _reconstructScale = [c decodeFloatForKey:@"MPSGuidedFilter.scale"], _reconstructOffset = [c decodeFloatForKey:@"MPSGuidedFilter.offset"];
    }
    return self;
}
- (void)encodeWithCoder:(NSCoder *)c
{
    [super encodeWithCoder:c];
    [c encodeInteger:(NSInteger)_kernelDiameter forKey:@"MPSGuidedFilter.kernelDiameter"], [c encodeFloat:_epsilon forKey:@"MPSGuidedFilter.epsilon"];
    [c encodeFloat:_reconstructScale forKey:@"MPSGuidedFilter.scale"], [c encodeFloat:_reconstructOffset forKey:@"MPSGuidedFilter.offset"];
    [c encodeBool:NO forKey:@"MPSGuidedFilter.rescale"], [c encodeBool:NO forKey:@"MPSGuidedFilter._reconstructionCoefficientsSampleBicubic"];
}
- (instancetype)copyWithZone:(NSZone *)zone device:(id<MTLDevice>)device
{
    MPSImageGuidedFilter *k = [[[self class] allocWithZone:zone] initWithDevice:device ?: self.device kernelDiameter:_kernelDiameter];
    k.options = self.options, k.label = self.label, k->_epsilon = _epsilon, k->_reconstructScale = _reconstructScale, k->_reconstructOffset = _reconstructOffset;
    return k;
}
- (void)regress:(NSString *)name on:(id<MTLCommandBuffer>)buffer from:(id<MTLTexture>)from textures:(NSArray *)textures weights:(id<MTLTexture>)weights
{
    MPSWork w = {.radius = (int)_kernelDiameter / 2, .a = _epsilon, .b = weights != nil};
    FinchMPSRun(self, buffer, name, [textures arrayByAddingObject:weights ?: from], &w, nil, nil, MTLSizeMake(from.width, from.height, 1));
}
- (void)encodeRegressionToCommandBuffer:(id<MTLCommandBuffer>)buffer sourceTexture:(id<MTLTexture>)from guidanceTexture:(id<MTLTexture>)guide weightsTexture:(id<MTLTexture>)weights
         destinationCoefficientsTexture:(id<MTLTexture>)to
{
    [self regress:@"regression" on:buffer from:from textures:@[from, guide, to] weights:weights];
}
- (void)encodeRegressionToCommandBuffer:(id<MTLCommandBuffer>)buffer sourceTexture:(id<MTLTexture>)from guidanceTexture:(id<MTLTexture>)guide weightsTexture:(id<MTLTexture>)weights
        destinationCoefficientsTextureA:(id<MTLTexture>)a destinationCoefficientsTextureB:(id<MTLTexture>)b
{
    [self regress:@"regressions" on:buffer from:from textures:@[from, guide, a, b] weights:weights];
}
/* The factors are first smoothed, by the mean of the window around each, then enlarged. */
- (id<MTLTexture>)smoothed:(id<MTLTexture>)t on:(id<MTLCommandBuffer>)buffer
{
    id<MTLTexture> to = FinchMPSBetween(buffer, t.width, t.height);
    MPSWork w = {.radius = (int)_kernelDiameter / 2};
    FinchMPSRun(self, buffer, @"mean", @[t, to], &w, nil, nil, MTLSizeMake(t.width, t.height, 1));
    return to;
}
- (void)reconstruct:(id<MTLCommandBuffer>)buffer guide:(id<MTLTexture>)guide a:(id<MTLTexture>)a b:(id<MTLTexture>)b to:(id<MTLTexture>)to
{
    MTLSamplerDescriptor *d = [MTLSamplerDescriptor new];
    d.minFilter = d.magFilter = MTLSamplerMinMagFilterLinear;
    MPSWork w = {.size = {(unsigned)to.width, (unsigned)to.height}, .a = _reconstructScale, .b = b != nil, .c = _reconstructOffset};
    a = [self smoothed:a on:buffer], b = b ? [self smoothed:b on:buffer] : nil;
    FinchMPSRun(self, buffer, @"reconstruction", @[guide, a, b ?: a, to], &w, nil, [buffer.device newSamplerStateWithDescriptor:d], MTLSizeMake(to.width, to.height, 1));
    FinchMPSDone(buffer, a);
    if (b) FinchMPSDone(buffer, b);
}
- (void)encodeReconstructionToCommandBuffer:(id<MTLCommandBuffer>)buffer guidanceTexture:(id<MTLTexture>)guide coefficientsTexture:(id<MTLTexture>)coefficients destinationTexture:(id<MTLTexture>)to
{
    [self reconstruct:buffer guide:guide a:coefficients b:nil to:to];
}
- (void)encodeReconstructionToCommandBuffer:(id<MTLCommandBuffer>)buffer guidanceTexture:(id<MTLTexture>)guide coefficientsTextureA:(id<MTLTexture>)a coefficientsTextureB:(id<MTLTexture>)b
                         destinationTexture:(id<MTLTexture>)to
{
    [self reconstruct:buffer guide:guide a:a b:b to:to];
}
@end

/* --- Canny's edges --- */

@implementation MPSImageCanny {
    float _transform[3];
}
@synthesize sigma = _sigma, highThreshold = _highThreshold, lowThreshold = _lowThreshold, useFastMode = _useFastMode;
- (const float *)colorTransform { return _transform; }
- (instancetype)initWithDevice:(id<MTLDevice>)device
{
    static const float gray[] = {0.299f, 0.587f, 0.114f};
    return [self initWithDevice:device linearToGrayScaleTransform:gray sigma:(float)M_SQRT2];
}
- (instancetype)initWithDevice:(id<MTLDevice>)device linearToGrayScaleTransform:(const float *)transform sigma:(const float)sigma
{
    if ((self = [super initWithDevice:device])) memcpy(_transform, transform, sizeof _transform), _sigma = sigma, _highThreshold = 0.4f, _lowThreshold = 0.2f;
    return self;
}
- (instancetype)initWithCoder:(NSCoder *)c device:(id<MTLDevice>)device
{
    if ((self = [super initWithCoder:c device:device])) {
        _sigma = [c decodeFloatForKey:@"MPSGaussianBlur.sigma"], _useFastMode = [c decodeBoolForKey:@"MPSImageCanny.fastMode"];
        _highThreshold = [c decodeFloatForKey:@"MPSImageCanny.highThresh"], _lowThreshold = [c decodeFloatForKey:@"MPSImageCanny.lowThresh"];
        _transform[0] = [c decodeFloatForKey:@"MPSImageCanny.transformR"], _transform[1] = [c decodeFloatForKey:@"MPSImageCanny.transformG"], _transform[2] = [c decodeFloatForKey:@"MPSImageCanny.transformB"];
    }
    return self;
}
- (void)encodeWithCoder:(NSCoder *)c
{
    [super encodeWithCoder:c];
    [c encodeFloat:_sigma forKey:@"MPSGaussianBlur.sigma"], [c encodeBool:_useFastMode forKey:@"MPSImageCanny.fastMode"], [c encodeFloat:0.1f forKey:@"MPSImageCanny.edgeTracingIterations"];
    [c encodeFloat:_highThreshold forKey:@"MPSImageCanny.highThresh"], [c encodeFloat:_lowThreshold forKey:@"MPSImageCanny.lowThresh"];
    [c encodeFloat:_transform[0] forKey:@"MPSImageCanny.transformR"], [c encodeFloat:_transform[1] forKey:@"MPSImageCanny.transformG"], [c encodeFloat:_transform[2] forKey:@"MPSImageCanny.transformB"];
}
/* (Edges are always followed to their end: useFastMode allows less, and asks for nothing.) */
- (void)filter:(id<MTLCommandBuffer>)buffer from:(id<MTLTexture>)from to:(id<MTLTexture>)to work:(MPSWork)w
{
    BOOL grays = FinchMPSChannels(to.pixelFormat) == 1 && FinchMPSChannels(from.pixelFormat) > 1;
    id<MTLTexture> one = from, smooth = FinchMPSBetween(buffer, w.size.x, w.size.y);
    if (grays) {
        MPSWork g = {.gray = {_transform[0], _transform[1], _transform[2], 0}, .size = {(unsigned)from.width, (unsigned)from.height}};
        [self run:@"grayed" on:buffer textures:@[from, one = FinchMPSBetween(buffer, from.width, from.height)] work:&g buffers:nil];
    }
    MPSImageGaussianBlur *blur = [[MPSImageGaussianBlur alloc] initWithDevice:self.device sigma:_sigma];
    blur.offset = self.offset, blur.edgeMode = self.edgeMode, [blur encodeToCommandBuffer:buffer sourceTexture:one destinationTexture:smooth];
    if (grays) FinchMPSDone(buffer, one);
    NSUInteger parts = grays ? 1 : MIN(FinchMPSChannels(from.pixelFormat), 3u), bytes = (NSUInteger)w.size.x * w.size.y * parts * 4;
    id<MTLBuffer> marks = [[FinchMPSPool poolOf:buffer] bufferOfLength:bytes], list = [[FinchMPSPool poolOf:buffer] bufferOfLength:bytes];
    w.a = _lowThreshold, w.b = _highThreshold, w.op = (int)parts;
    [self run:@"thinned" on:buffer textures:@[smooth] work:&w buffers:@[marks]];
    [self run:@"tracked" on:buffer textures:nil work:&w buffers:@[marks, list] sampler:nil threads:MTLSizeMake(parts, 1, 1)];
    [self run:@"marked" on:buffer textures:@[to] work:&w buffers:@[marks]];
    FinchMPSDone(buffer, smooth), FinchMPSDone(buffer, marks), FinchMPSDone(buffer, list);
}
@end

/* --- lines --- */

@implementation MPSImageEDLines
@synthesize clipRectSource = _clipRectSource, gaussianSigma = _gaussianSigma, minLineLength = _minLineLength, maxLines = _maxLines, detailRatio = _detailRatio, gradientThreshold = _gradientThreshold,
            lineErrorThreshold = _lineErrorThreshold, mergeLocalityThreshold = _mergeLocalityThreshold;
- (instancetype)initWithDevice:(id<MTLDevice>)device
{
    return [self initWithDevice:device gaussianSigma:2 minLineLength:32 maxLines:256 detailRatio:32 gradientThreshold:0.2f lineErrorThreshold:0.05f mergeLocalityThreshold:0.0025f];
}
- (instancetype)initWithDevice:(id<MTLDevice>)device gaussianSigma:(const float)sigma minLineLength:(const unsigned short)length maxLines:(const NSUInteger)lines detailRatio:(const unsigned short)ratio
             gradientThreshold:(const float)gradient lineErrorThreshold:(const float)error mergeLocalityThreshold:(const float)merge
{
    if ((self = [super initWithDevice:device])) {
        _gaussianSigma = sigma, _minLineLength = length, _maxLines = lines, _detailRatio = ratio, _gradientThreshold = gradient, _lineErrorThreshold = error, _mergeLocalityThreshold = merge;
        _clipRectSource = MPSRectNoClip;
    }
    return self;
}
- (instancetype)initWithCoder:(NSCoder *)c device:(id<MTLDevice>)device
{
    if (!(self = [super initWithCoder:c device:device])) return nil;
    _gaussianSigma = [c decodeFloatForKey:@"MPSGaussianBlur.sigma"], _maxLines = (NSUInteger)[c decodeIntegerForKey:@"MPSImageEDLines.maxLines"];
    _gradientThreshold = [c decodeFloatForKey:@"MPSImageEDLines.gradientThreshold"], _lineErrorThreshold = [c decodeFloatForKey:@"MPSImageEDLines.lineErrorThreshold"];
    _clipRectSource = FinchMPSRegionFrom(c, @"MPSImageEDLines.clipRectSource");
    /* (macOS's archives don't have these: it writes the least length as maxLines.) */
    BOOL whole = [c containsValueForKey:@"MPSImageEDLines.minLineLength"];
    _minLineLength = whole ? (unsigned short)[c decodeIntegerForKey:@"MPSImageEDLines.minLineLength"] : (unsigned short)_maxLines, _maxLines = whole ? _maxLines : 256;
    _detailRatio = whole ? (unsigned short)[c decodeIntegerForKey:@"MPSImageEDLines.detailRatio"] : 32, _mergeLocalityThreshold = whole ? [c decodeFloatForKey:@"MPSImageEDLines.mergeLocalityThreshold"] : 0.0025f;
    return self;
}
- (void)encodeWithCoder:(NSCoder *)c
{
    [super encodeWithCoder:c];
    [c encodeFloat:_gaussianSigma forKey:@"MPSGaussianBlur.sigma"], [c encodeInteger:(NSInteger)_maxLines forKey:@"MPSImageEDLines.maxLines"], [c encodeInteger:_minLineLength forKey:@"MPSImageEDLines.minLineLength"];
    [c encodeFloat:_gradientThreshold forKey:@"MPSImageEDLines.gradientThreshold"], [c encodeFloat:_lineErrorThreshold forKey:@"MPSImageEDLines.lineErrorThreshold"];
    [c encodeInteger:_detailRatio forKey:@"MPSImageEDLines.detailRatio"], [c encodeFloat:_mergeLocalityThreshold forKey:@"MPSImageEDLines.mergeLocalityThreshold"];
    FinchMPSRegionTo(c, @"MPSImageEDLines.clipRectSource", _clipRectSource);
}
- (instancetype)copyWithZone:(NSZone *)zone device:(id<MTLDevice>)device
{
    MPSImageEDLines *k = [[[self class] allocWithZone:zone] initWithDevice:device ?: self.device gaussianSigma:_gaussianSigma minLineLength:_minLineLength maxLines:_maxLines detailRatio:_detailRatio
                                                         gradientThreshold:_gradientThreshold lineErrorThreshold:_lineErrorThreshold mergeLocalityThreshold:_mergeLocalityThreshold];
    k.options = self.options, k.label = self.label, k.clipRectSource = _clipRectSource;
    return k;
}
- (void)encodeToCommandBuffer:(id<MTLCommandBuffer>)buffer sourceTexture:(id<MTLTexture>)from destinationTexture:(id<MTLTexture>)to endpointBuffer:(id<MTLBuffer>)ends endpointOffset:(NSUInteger)offset
{
    MPSRequire(buffer && from && ends, "there must be a command buffer, a source and a buffer for the lines");
    MPSRequire(!(offset & 31), "endpointOffset must be a multiple of 32");
    MPSRequire(offset <= ends.length && 4 + _maxLines * 8 <= ends.length - offset, "the buffer's %lu bytes don't hold %lu lines from %lu on", ends.length, _maxLines, offset);
    MTLRegion r = FinchMPSWithin(_clipRectSource, MTLSizeMake(from.width, from.height, 1));
    NSUInteger pixels = r.size.width * r.size.height;
    /* A pixel for the usual error, as the algorithm's authors have. */
    MPSWork w = {.origin = {(unsigned)r.origin.x, (unsigned)r.origin.y}, .size = {(unsigned)r.size.width, (unsigned)r.size.height}, .a = _gradientThreshold, .b = MAX(20 * _lineErrorThreshold, 0.5f),
                 .c = _mergeLocalityThreshold * hypotf(from.width, from.height), .radius = _minLineLength, .radius2 = MAX(_detailRatio, 1), .op = (int)_maxLines};
    if (!pixels) {
        id<MTLBlitCommandEncoder> none = [buffer blitCommandEncoder];
        [none fillBuffer:ends range:NSMakeRange(offset, 4) value:0], [none endEncoding];
        return;
    }
    MPSWork whole = {.size = {(unsigned)from.width, (unsigned)from.height}};
    id<MTLTexture> held = FinchMPSBetween(buffer, from.width, from.height), smooth = FinchMPSBetween(buffer, r.size.width, r.size.height);
    FinchMPSRun(self, buffer, @"held", @[from, held], &whole, nil, nil, MTLSizeMake(from.width, from.height, 1));
    MPSImageGaussianBlur *blur = [[MPSImageGaussianBlur alloc] initWithDevice:self.device sigma:_gaussianSigma];
    blur.offset = (MPSOffset){(NSInteger)r.origin.x, (NSInteger)r.origin.y, 0}, blur.edgeMode = MPSImageEdgeModeClamp;
    [blur encodeToCommandBuffer:buffer sourceTexture:held destinationTexture:smooth], FinchMPSDone(buffer, held);
    FinchMPSPool *pool = [FinchMPSPool poolOf:buffer];
    id<MTLBuffer> slopes = [pool bufferOfLength:pixels * 8], marks = [pool bufferOfLength:pixels * 4], chain = [pool bufferOfLength:pixels * 8];
    FinchMPSRun(self, buffer, @"slopes", @[smooth], &w, @[slopes, marks], nil, MTLSizeMake(r.size.width, r.size.height, 1));
    FinchMPSRun(self, buffer, @"findLines", @[], &w, @[slopes, marks, chain, [FinchMPSPart of:ends at:offset]], nil, MTLSizeMake(1, 1, 1));
    if (to) {
        FinchMPSRun(self, buffer, @"drawn", @[to], &w, @[marks], nil, MTLSizeMake(r.size.width, r.size.height, 1));
    }
    FinchMPSDone(buffer, smooth), FinchMPSDone(buffer, slopes), FinchMPSDone(buffer, marks), FinchMPSDone(buffer, chain);
}
@end

/* --- images and the rows of matrices --- */

/* One picture and one row, either way. */
static void
copyRow(MPSKernel *k, id<MTLCommandBuffer> buffer, NSString *name, MPSImage *image, NSUInteger index, MPSMatrix *m, MTLOrigin origin, NSUInteger batch, NSUInteger row, MPSDataLayout layout)
{
    NSUInteger parts = image.featureChannels, size = m.dataType == MPSDataTypeFloat16 ? 2 : 4, slices = (parts + 3) / 4;
    MPSRequire(m.dataType == MPSDataTypeFloat16 || m.dataType == MPSDataTypeFloat32, "the matrix must be of MPSDataTypeFloat32 or MPSDataTypeFloat16");
    MPSRequire(origin.z == 0 && origin.x + row < m.rows && batch < m.matrices && origin.y + image.width * image.height * parts <= m.columns, "the image (%lu x %lu x %lu) doesn't fit in the matrix (%lu x %lu) from %lu, %lu on",
               image.width, image.height, parts, m.rows, m.columns, origin.x + row, origin.y);
    FinchMPSPart *at = [FinchMPSPart of:m.data at:m.offset + batch * m.matrixBytes + (origin.x + row) * m.rowBytes + origin.y * size];
    for (NSUInteger s = 0; s < slices; s++) {
        MPSWork w = {.size = {(unsigned)image.width, (unsigned)image.height}, .radius = (int)parts, .op = (int)s * 4, .b = size == 2, .c = layout == MPSDataLayoutFeatureChannelsxHeightxWidth};
        FinchMPSRun(k, buffer, name, @[FinchMPSSlice(image.texture, index * slices + s, 0)], &w, @[at, at], nil, MTLSizeMake(image.width, image.height, 1));
    }
}
#define COPIES(Name, origin, batch)                                                                                                                   \
    -(instancetype)initWithDevice : (id<MTLDevice>)device dataLayout : (MPSDataLayout)layout                                                                   \
    {                                                                                                                                                          \
        if ((self = [super initWithDevice:device])) _dataLayout = layout;                                                                                      \
        return self;                                                                                                                                           \
    }                                                                                                                                                          \
    -(instancetype)initWithCoder : (NSCoder *)c device : (id<MTLDevice>)device                                                                                 \
    {                                                                                                                                                          \
        if ((self = [super initWithCoder:c device:device])) {                                                                                                  \
            _dataLayout = (MPSDataLayout)[c decodeIntegerForKey:@"MPSImageCopyToMatrix.dataLayout"], batch = (NSUInteger)[c decodeIntegerForKey:@"MPSImageCopyToMatrix.destinationMatrixBatchIndex"]; \
            origin = MTLOriginMake((NSUInteger)[c decodeIntegerForKey:@"MPSImageCopyToMatrix.destinationMatrixOriginX"], (NSUInteger)[c decodeIntegerForKey:@"MPSImageCopyToMatrix.destinationMatrixOriginY"], \
                                   (NSUInteger)[c decodeIntegerForKey:@"MPSImageCopyToMatrix.destinationMatrixOriginZ"]);                                      \
        }                                                                                                                                                      \
        return self;                                                                                                                                           \
    }                                                                                                                                                          \
    -(void)encodeWithCoder : (NSCoder *)c                                                                                                                      \
    {                                                                                                                                                          \
        [super encodeWithCoder:c];                                                                                                                             \
        [c encodeInteger:(NSInteger)_dataLayout forKey:@"MPSImageCopyToMatrix.dataLayout"], [c encodeInteger:(NSInteger)batch forKey:@"MPSImageCopyToMatrix.destinationMatrixBatchIndex"]; \
        [c encodeInteger:(NSInteger)origin.x forKey:@"MPSImageCopyToMatrix.destinationMatrixOriginX"], [c encodeInteger:(NSInteger)origin.y forKey:@"MPSImageCopyToMatrix.destinationMatrixOriginY"]; \
        [c encodeInteger:(NSInteger)origin.z forKey:@"MPSImageCopyToMatrix.destinationMatrixOriginZ"];                                                         \
    }                                                                                                                                                          \
    -(instancetype)copyWithZone : (NSZone *)zone device : (id<MTLDevice>)device                                                                                \
    {                                                                                                                                                          \
        Name *k = [[[self class] allocWithZone:zone] initWithDevice:device ?: self.device dataLayout:_dataLayout];                                             \
        k.options = self.options, k.label = self.label, k->origin = origin, k->batch = batch;                                                                  \
        return k;                                                                                                                                              \
    }
@implementation MPSImageCopyToMatrix
@synthesize destinationMatrixOrigin = _origin, destinationMatrixBatchIndex = _batch, dataLayout = _dataLayout;
COPIES(MPSImageCopyToMatrix, _origin, _batch)
- (void)encodeToCommandBuffer:(id<MTLCommandBuffer>)buffer sourceImage:(MPSImage *)image destinationMatrix:(MPSMatrix *)m
{
    for (NSUInteger i = 0; i < image.numberOfImages; i++) copyRow(self, buffer, @"toRow", image, i, m, _origin, _batch, i, _dataLayout);
    FinchMPSWasRead(image);
}
- (void)encodeBatchToCommandBuffer:(id<MTLCommandBuffer>)buffer sourceImages:(MPSImageBatch *)images destinationMatrix:(MPSMatrix *)m
{
    for (NSUInteger i = 0; i < images.count; i++) copyRow(self, buffer, @"toRow", images[i], 0, m, _origin, _batch, i, _dataLayout), FinchMPSWasRead(images[i]);
}
@end
@implementation MPSMatrixCopyToImage
@synthesize sourceMatrixOrigin = _origin, sourceMatrixBatchIndex = _batch, dataLayout = _dataLayout;
COPIES(MPSMatrixCopyToImage, _origin, _batch)
- (void)encodeToCommandBuffer:(id<MTLCommandBuffer>)buffer sourceMatrix:(MPSMatrix *)m destinationImage:(MPSImage *)image
{
    for (NSUInteger i = 0; i < image.numberOfImages; i++) copyRow(self, buffer, @"fromRow", image, i, m, _origin, _batch, i, _dataLayout);
    FinchMPSWasRead(m);
}
- (void)encodeBatchToCommandBuffer:(id<MTLCommandBuffer>)buffer sourceMatrix:(MPSMatrix *)m destinationImages:(MPSImageBatch *)images
{
    for (NSUInteger i = 0; i < images.count; i++) copyRow(self, buffer, @"fromRow", images[i], 0, m, _origin, _batch, i, _dataLayout);
    FinchMPSWasRead(m);
}
@end
