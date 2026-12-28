// SPDX-License-Identifier: MIT OR Apache-2.0
// Histograms, and pictures changed after them.
#import "MPSImageFinch.h"

static void
infoTo(NSCoder *c, NSString *prefix, MPSImageHistogramInfo i)
{
    [c encodeInteger:(NSInteger)i.numberOfHistogramEntries forKey:[prefix stringByAppendingString:@".histogramEntries"]], [c encodeBool:i.histogramForAlpha forKey:[prefix stringByAppendingString:@".histogramAlpha"]];
    for (int n = 0; n < 4; n++) {
        [c encodeFloat:i.minPixelValue[n] forKey:[prefix stringByAppendingFormat:@".minPixelValue%c", "XYZW"[n]]];
        [c encodeFloat:i.maxPixelValue[n] forKey:[prefix stringByAppendingFormat:@".maxPixelValue%c", "XYZW"[n]]];
    }
}
static MPSImageHistogramInfo
infoFrom(NSCoder *c, NSString *prefix)
{
    MPSImageHistogramInfo i = {(NSUInteger)[c decodeIntegerForKey:[prefix stringByAppendingString:@".histogramEntries"]], [c decodeBoolForKey:[prefix stringByAppendingString:@".histogramAlpha"]], {}, {}};
    for (int n = 0; n < 4; n++) {
        i.minPixelValue[n] = [c decodeFloatForKey:[prefix stringByAppendingFormat:@".minPixelValue%c", "XYZW"[n]]];
        i.maxPixelValue[n] = [c decodeFloatForKey:[prefix stringByAppendingFormat:@".maxPixelValue%c", "XYZW"[n]]];
    }
    return i;
}
static void
check(MPSImageHistogramInfo i, NSUInteger least)
{
    MPSRequire(i.numberOfHistogramEntries >= least && !(i.numberOfHistogramEntries & (i.numberOfHistogramEntries - 1)), "numberOfHistogramEntries (%lu) must be a power of 2, and at least %lu", i.numberOfHistogramEntries, least);
}
static NSUInteger
counted(MPSImageHistogramInfo i, MTLPixelFormat format)
{
    NSUInteger n = FinchMPSChannels(format);
    return n == 4 && !i.histogramForAlpha ? 3 : n;
}
static MPSWork
workFor(MPSImageHistogramInfo i, MTLPixelFormat format)
{
    return (MPSWork){.radius = (int)i.numberOfHistogramEntries, .op = (int)counted(i, format), .least = i.minPixelValue, .most = i.maxPixelValue};
}
/* What both kinds of histogram do: ends is the texture with the smallest and largest value, or nil. */
static void
count(MPSKernel *k, id<MTLCommandBuffer> buffer, id<MTLTexture> from, MTLRegion clip, id<MTLTexture> ends, id<MTLBuffer> histogram, NSUInteger offset, BOOL zero, MPSImageHistogramInfo info, vector_float4 over)
{
    MPSRequire(buffer && from && histogram, "there must be a command buffer, a source and a buffer for the histogram");
    MPSRequire(!(offset & 31), "histogramOffset (%lu) must be a multiple of 32", offset);
    MPSWork w = workFor(info, from.pixelFormat);
    size_t bytes = (size_t)w.op * info.numberOfHistogramEntries * 4;
    MPSRequire(offset + bytes <= histogram.length, "the histogram has %zu bytes from %lu on, and its buffer %lu in all", bytes, offset, histogram.length);
    if (zero) {
        id<MTLBlitCommandEncoder> e = [buffer blitCommandEncoder];
        [e fillBuffer:histogram range:NSMakeRange(offset, bytes) value:0], [e endEncoding];
    }
    MTLRegion r = FinchMPSWithin(clip, MTLSizeMake(from.width, from.height, 1));
    w.first.offset = (simd_int2){(int)r.origin.x, (int)r.origin.y}, w.over = over;
    if (ends) w.op |= 256;
    id<MTLTexture> one = FinchMPSSlice(from, 0, 0);
    FinchMPSRun(k, buffer, @"counted", @[one, ends ?: one], &w, @[[FinchMPSPart of:histogram at:offset]], nil, r.size);
}

#define HISTOGRAM(Prefix)                                                                                                                                       \
    -(instancetype)initWithDevice : (id<MTLDevice>)device histogramInfo : (const MPSImageHistogramInfo *)info                                                  \
    {                                                                                                                                                          \
        check(*info, 1);                                                                                                                                       \
        if ((self = [super initWithDevice:device])) _histogramInfo = *info, _clipRectSource = MPSRectNoClip, _zeroHistogram = YES;                             \
        return self;                                                                                                                                           \
    }                                                                                                                                                          \
    -(instancetype)initWithCoder : (NSCoder *)c device : (id<MTLDevice>)device                                                                                 \
    {                                                                                                                                                          \
        if ((self = [super initWithCoder:c device:device]))                                                                                                    \
            _histogramInfo = infoFrom(c, @Prefix), _clipRectSource = FinchMPSRegionFrom(c, @Prefix ".clipRectSource"), _zeroHistogram = [c decodeBoolForKey:@Prefix ".zeroHistogram"]; \
        return self;                                                                                                                                           \
    }                                                                                                                                                          \
    -(size_t)histogramSizeForSourceFormat : (MTLPixelFormat)format { return counted(_histogramInfo, format) * _histogramInfo.numberOfHistogramEntries * 4; }

@implementation MPSImageHistogram
@synthesize clipRectSource = _clipRectSource, zeroHistogram = _zeroHistogram, minPixelThresholdValue = _minPixelThresholdValue, histogramInfo = _histogramInfo;
HISTOGRAM("MPSImageHistogram")
- (void)encodeWithCoder:(NSCoder *)c
{
    [super encodeWithCoder:c], infoTo(c, @"MPSImageHistogram", _histogramInfo), FinchMPSRegionTo(c, @"MPSImageHistogram.clipRectSource", _clipRectSource);
    [c encodeBool:_zeroHistogram forKey:@"MPSImageHistogram.zeroHistogram"];
    for (int n = 0; n < 4; n++) [c encodeFloat:_minPixelThresholdValue[n] forKey:[NSString stringWithFormat:@"MPSImageHistogram.minPixelThresholdValue%c", "XYZW"[n]]];
}
- (instancetype)copyWithZone:(NSZone *)zone device:(id<MTLDevice>)device
{
    MPSImageHistogram *k = [[[self class] allocWithZone:zone] initWithDevice:device ?: self.device histogramInfo:&_histogramInfo];
    k.options = self.options, k.label = self.label, k->_clipRectSource = _clipRectSource, k->_zeroHistogram = _zeroHistogram, k->_minPixelThresholdValue = _minPixelThresholdValue;
    return k;
}
- (void)encodeToCommandBuffer:(id<MTLCommandBuffer>)buffer sourceTexture:(id<MTLTexture>)from histogram:(id<MTLBuffer>)histogram histogramOffset:(NSUInteger)offset
{
    count(self, buffer, from, _clipRectSource, nil, histogram, offset, _zeroHistogram, _histogramInfo, _minPixelThresholdValue);
}
@end

@implementation MPSImageNormalizedHistogram
@synthesize clipRectSource = _clipRectSource, zeroHistogram = _zeroHistogram, histogramInfo = _histogramInfo;
HISTOGRAM("MPSImageNormalizedHistogram")
- (void)encodeWithCoder:(NSCoder *)c
{
    [super encodeWithCoder:c], infoTo(c, @"MPSImageNormalizedHistogram", _histogramInfo), FinchMPSRegionTo(c, @"MPSImageNormalizedHistogram.clipRectSource", _clipRectSource);
    [c encodeBool:_zeroHistogram forKey:@"MPSImageNormalizedHistogram.zeroHistogram"];
}
- (instancetype)copyWithZone:(NSZone *)zone device:(id<MTLDevice>)device
{
    MPSImageNormalizedHistogram *k = [[[self class] allocWithZone:zone] initWithDevice:device ?: self.device histogramInfo:&_histogramInfo];
    k.options = self.options, k.label = self.label, k->_clipRectSource = _clipRectSource, k->_zeroHistogram = _zeroHistogram;
    return k;
}
- (void)encodeToCommandBuffer:(id<MTLCommandBuffer>)buffer sourceTexture:(id<MTLTexture>)from minmaxTexture:(id<MTLTexture>)ends histogram:(id<MTLBuffer>)histogram histogramOffset:(NSUInteger)offset
{
    MPSRequire(ends, "there must be a texture for the smallest and the largest value");
    MPSImageStatisticsMinAndMax *k = [[MPSImageStatisticsMinAndMax alloc] initWithDevice:self.device];
    k.clipRectSource = _clipRectSource, [k encodeToCommandBuffer:buffer sourceTexture:from destinationTexture:ends];
    count(self, buffer, from, _clipRectSource, ends, histogram, offset, _zeroHistogram, _histogramInfo, (vector_float4){-INFINITY, -INFINITY, -INFINITY, -INFINITY});
}
@end

/* What an equalization and a specification share: a table of what each bin becomes, made on the GPU and kept until the next. (A copy of the kernel has none.) */
#define CHANGED(Prefix)                                                                                                                                         \
    -(instancetype)initWithDevice : (id<MTLDevice>)device histogramInfo : (const MPSImageHistogramInfo *)info                                                  \
    {                                                                                                                                                          \
        check(*info, 256);                                                                                                                                     \
        if ((self = [super initWithDevice:device])) _histogramInfo = *info;                                                                                    \
        return self;                                                                                                                                           \
    }                                                                                                                                                          \
    -(instancetype)initWithCoder : (NSCoder *)c device : (id<MTLDevice>)device                                                                                 \
    {                                                                                                                                                          \
        if ((self = [super initWithCoder:c device:device])) _histogramInfo = infoFrom(c, @Prefix);                                                             \
        return self;                                                                                                                                           \
    }                                                                                                                                                          \
    -(void)encodeWithCoder : (NSCoder *)c { [super encodeWithCoder:c], infoTo(c, @Prefix, _histogramInfo); }                                                   \
    -(void)filter : (id<MTLCommandBuffer>)buffer from : (id<MTLTexture>)from to : (id<MTLTexture>)to work : (MPSWork)w                                         \
    {                                                                                                                                                          \
        MPSRequire(_table, "encodeTransformToCommandBuffer:... must come first");                                                                              \
        MPSWork i = workFor(_histogramInfo, from.pixelFormat);                                                                                                 \
        w.radius = i.radius, w.op = i.op, w.least = i.least, w.most = i.most;                                                                                  \
        [self run:@"looked" on:buffer textures:@[from, to] work:&w buffers:@[_table]];                                                                         \
    }

@implementation MPSImageHistogramEqualization {
    id<MTLBuffer> _table;
}
@synthesize histogramInfo = _histogramInfo;
CHANGED("MPSImageHistogramEqualization")
- (void)encodeTransformToCommandBuffer:(id<MTLCommandBuffer>)buffer sourceTexture:(id<MTLTexture>)from histogram:(id<MTLBuffer>)histogram histogramOffset:(NSUInteger)offset
{
    MPSWork w = workFor(_histogramInfo, from.pixelFormat);
    _table = [self.device newBufferWithLength:(NSUInteger)w.radius * 16 options:MTLResourceStorageModePrivate];
    FinchMPSRun(self, buffer, @"cumulative", nil, &w, @[[FinchMPSPart of:histogram at:offset], _table], nil, MTLSizeMake((NSUInteger)w.op, 1, 1));
}
@end

@implementation MPSImageHistogramSpecification {
    id<MTLBuffer> _table;
}
@synthesize histogramInfo = _histogramInfo;
CHANGED("MPSImageHistogramSpecification")
- (void)encodeTransformToCommandBuffer:(id<MTLCommandBuffer>)buffer sourceTexture:(id<MTLTexture>)from sourceHistogram:(id<MTLBuffer>)source sourceHistogramOffset:(NSUInteger)offset
                      desiredHistogram:(id<MTLBuffer>)desired desiredHistogramOffset:(NSUInteger)desiredOffset
{
    MPSWork w = workFor(_histogramInfo, from.pixelFormat);
    _table = [self.device newBufferWithLength:(NSUInteger)w.radius * 16 options:MTLResourceStorageModePrivate];
    FinchMPSRun(self, buffer, @"specified", nil, &w, @[[FinchMPSPart of:source at:offset], [FinchMPSPart of:desired at:desiredOffset], _table], nil, MTLSizeMake((NSUInteger)w.op, 1, 1));
}
@end
