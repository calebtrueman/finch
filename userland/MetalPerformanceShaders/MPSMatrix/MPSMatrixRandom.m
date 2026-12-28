// SPDX-License-Identifier: MIT OR Apache-2.0
// Random numbers in matrices and vectors. Philox's are macOS's, number for number. The twister's aren't: macOS's 16 generators have parameters of their own, Finch's the first 16 that its author published.
#import "MPSMatrixFinch.h"
#import "MPSTwisters.h"

@implementation MPSMatrixRandomDistributionDescriptor
@synthesize distributionType = _distributionType, minimum = _minimum, maximum = _maximum, mean = _mean, standardDeviation = _standardDeviation;
- (instancetype)init
{
    if ((self = [super init])) _distributionType = MPSMatrixRandomDistributionDefault;
    return self;
}
+ (MPSMatrixRandomDistributionDescriptor *)defaultDistributionDescriptor { return [self new]; }
+ (MPSMatrixRandomDistributionDescriptor *)uniformDistributionDescriptorWithMinimum:(float)minimum maximum:(float)maximum
{
    MPSMatrixRandomDistributionDescriptor *d = [self new];
    d->_distributionType = MPSMatrixRandomDistributionUniform, d->_minimum = minimum, d->_maximum = maximum;
    d->_mean = (minimum + maximum) / 2, d->_standardDeviation = (maximum - minimum) / sqrtf(12);
    return d;
}
+ (MPSMatrixRandomDistributionDescriptor *)normalDistributionDescriptorWithMean:(float)mean standardDeviation:(float)deviation
{
    return [self normalDistributionDescriptorWithMean:mean standardDeviation:deviation minimum:-INFINITY maximum:INFINITY];
}
+ (MPSMatrixRandomDistributionDescriptor *)normalDistributionDescriptorWithMean:(float)mean standardDeviation:(float)deviation minimum:(float)minimum maximum:(float)maximum
{
    MPSMatrixRandomDistributionDescriptor *d = [self new];
    d->_distributionType = MPSMatrixRandomDistributionNormal, d->_minimum = minimum, d->_maximum = maximum, d->_mean = mean, d->_standardDeviation = deviation;
    return d;
}
- (id)copyWithZone:(NSZone *)zone
{
    MPSMatrixRandomDistributionDescriptor *d = [[self class] new];
    d->_distributionType = _distributionType, d->_minimum = _minimum, d->_maximum = _maximum, d->_mean = _mean, d->_standardDeviation = _standardDeviation;
    return d;
}
@end

@interface MPSMatrixRandom () {
@protected
    MPSMatrixRandomDistributionDescriptor *_distribution;
    NSUInteger _seed;
    id<MTLBuffer> _states;          /* how far the generators are */
}
@end
@interface MPSMatrixRandom (Kinds)
- (void)draw:(id<MTLCommandBuffer>)buffer work:(MPSMatrixWork)w to:(FinchMPSPart *)to;
- (NSUInteger)lengthOfStates;
@end
@implementation MPSMatrixRandom
@synthesize destinationDataType = _destinationDataType, batchStart = _batchStart, batchSize = _batchSize;
- (instancetype)initWithDevice:(id<MTLDevice>)device type:(MPSDataType)type seed:(NSUInteger)seed distribution:(MPSMatrixRandomDistributionDescriptor *)d
{
    MPSRequire(type == MPSDataTypeUInt32 || type == MPSDataTypeFloat32, "random numbers are 32-bit integers or floats");
    if ((self = [super initWithDevice:device])) {
        _destinationDataType = type, _seed = seed, _distribution = [d copy], _batchSize = 1;
        _states = [device newBufferWithLength:self.lengthOfStates options:MTLResourceStorageModeShared];
    }
    return self;
}
- (MPSMatrixRandomDistribution)distributionType { return _distribution.distributionType; }
- (instancetype)initWithCoder:(NSCoder *)c device:(id<MTLDevice>)device
{
    if ((self = [super initWithCoder:c device:device])) {
        _destinationDataType = (MPSDataType)[c decodeIntegerForKey:@"kMPSMatrixRandomDataTypeKey"];
        _batchStart = (NSUInteger)[c decodeIntegerForKey:@"kMPSMatrixRandomBatchStartKey"], _batchSize = (NSUInteger)[c decodeIntegerForKey:@"kMPSMatrixRandomBatchSizeKey"];
        _distribution = [MPSMatrixRandomDistributionDescriptor new];
        _distribution.distributionType = (MPSMatrixRandomDistribution)[c decodeIntegerForKey:@"kMPSMatrixRandomDistributionKey"];
        _distribution.minimum = [c decodeFloatForKey:@"Finch.minimum"], _distribution.maximum = [c decodeFloatForKey:@"Finch.maximum"];
        _distribution.mean = [c decodeFloatForKey:@"Finch.mean"], _distribution.standardDeviation = [c decodeFloatForKey:@"Finch.standardDeviation"];
        _seed = (NSUInteger)[c decodeIntegerForKey:@"Finch.seed"];
        _states = [device newBufferWithLength:self.lengthOfStates options:MTLResourceStorageModeShared];
    }
    return self;
}
/* (macOS's archives lack the seed and the range.) */
- (void)encodeWithCoder:(NSCoder *)c
{
    [super encodeWithCoder:c];
    [c encodeInteger:_destinationDataType forKey:@"kMPSMatrixRandomDataTypeKey"], [c encodeInteger:_destinationDataType forKey:@"kMPSParallelRandomDataTypeKey"];
    [c encodeInteger:(NSInteger)self.distributionType forKey:@"kMPSMatrixRandomDistributionKey"], [c encodeInteger:(NSInteger)self.distributionType forKey:@"kMPSParallelRandomDistributionKey"];
    [c encodeInteger:(NSInteger)_batchStart forKey:@"kMPSMatrixRandomBatchStartKey"], [c encodeInteger:(NSInteger)_batchSize forKey:@"kMPSMatrixRandomBatchSizeKey"];
    [c encodeInteger:0 forKey:@"kMPSParallelRandomGeneratorKey"];
    [c encodeFloat:_distribution.minimum forKey:@"Finch.minimum"], [c encodeFloat:_distribution.maximum forKey:@"Finch.maximum"];
    [c encodeFloat:_distribution.mean forKey:@"Finch.mean"], [c encodeFloat:_distribution.standardDeviation forKey:@"Finch.standardDeviation"];
    [c encodeInteger:(NSInteger)_seed forKey:@"Finch.seed"];
}
- (instancetype)copyWithZone:(NSZone *)zone device:(id<MTLDevice>)device
{
    MPSMatrixRandom *k = [[[self class] allocWithZone:zone] initWithDevice:device ?: self.device type:_destinationDataType seed:_seed distribution:_distribution];
    k.options = self.options, k.label = self.label, k->_batchStart = _batchStart, k->_batchSize = _batchSize;
    memcpy(k->_states.contents, _states.contents, _states.length);
    return k;
}
/* Some numbers, from one of the buffer's on. */
- (void)fill:(id<MTLCommandBuffer>)buffer to:(FinchMPSPart *)to at:(NSUInteger)at count:(NSUInteger)count
{
    MPSMatrixRandomDistributionDescriptor *d = _distribution;
    MPSRequire((d.distributionType == MPSMatrixRandomDistributionDefault) == (_destinationDataType == MPSDataTypeUInt32), "the default distribution is one of 32-bit integers, the others are of 32-bit floats");
    double (^below)(float) = ^double(float v) { return erfc((d.mean - (double)v) / d.standardDeviation / M_SQRT2) / 2; };
    MPSMatrixWork w = {.c = {.at = (unsigned)at}, .columns = (unsigned)count, .inner = (unsigned)((count + 3) / 4), .op = (unsigned)self.distributionType, .low = d.minimum, .high = d.maximum,
        .most = nextafterf(d.maximum, d.minimum), .mean = d.mean, .deviation = d.standardDeviation};
    if (w.op == MPSMatrixRandomDistributionNormal) w.from = (float)below(d.minimum), w.to = (float)below(d.maximum);
    [self draw:buffer work:w to:to];
}
- (void)encodeToCommandBuffer:(id<MTLCommandBuffer>)buffer destinationVector:(MPSVector *)v
{
    MPSRequire(v.dataType == _destinationDataType, "the vector's numbers aren't destinationDataType");
    MPSRequire(_batchStart < v.vectors, "batchStart (%lu) is beyond the %lu vectors", _batchStart, v.vectors);
    for (NSUInteger i = _batchStart; i < v.vectors && i - _batchStart < _batchSize; i++) [self fill:buffer to:[FinchMPSPart of:v.data at:v.offset] at:i * v.vectorBytes / 4 count:v.length];
}
/* The numbers go on from row to row, through what's between them too, as on macOS. */
- (void)encodeToCommandBuffer:(id<MTLCommandBuffer>)buffer destinationMatrix:(MPSMatrix *)m
{
    MPSRequire(m.dataType == _destinationDataType, "the matrix's numbers aren't destinationDataType");
    MPSRequire(_batchStart < m.matrices, "batchStart (%lu) is beyond the %lu matrices", _batchStart, m.matrices);
    id<MTLBuffer> data = m.data;
    for (NSUInteger i = _batchStart; i < m.matrices && i - _batchStart < _batchSize; i++) {
        NSUInteger at = i * m.matrixBytes, bytes = MIN(m.rows * m.rowBytes, data.length - m.offset - at);
        [self fill:buffer to:[FinchMPSPart of:data at:m.offset] at:at / 4 count:bytes / 4];
    }
}
@end

#define INITS                                                                                                                                                  \
    -(instancetype)initWithDevice : (id<MTLDevice>)device { return [self initWithDevice:device destinationDataType:MPSDataTypeUInt32 seed:0]; }                \
    -(instancetype)initWithDevice : (id<MTLDevice>)device destinationDataType : (MPSDataType)type seed : (NSUInteger)seed                                      \
    {                                                                                                                                                          \
        return [self initWithDevice:device destinationDataType:type seed:seed distributionDescriptor:MPSMatrixRandomDistributionDescriptor.defaultDistributionDescriptor]; \
    }                                                                                                                                                          \
    -(instancetype)initWithDevice : (id<MTLDevice>)device destinationDataType : (MPSDataType)type seed : (NSUInteger)seed distributionDescriptor               \
        : (MPSMatrixRandomDistributionDescriptor *)d                                                                                                           \
    {                                                                                                                                                          \
        return [self initWithDevice:device type:type seed:seed distribution:d];                                                                                \
    }

@implementation MPSMatrixRandomPhilox
INITS
enum { Generators = 4096 };
- (NSUInteger)lengthOfStates { return Generators * 16; }
- (instancetype)initWithDevice:(id<MTLDevice>)device type:(MPSDataType)type seed:(NSUInteger)seed distribution:(MPSMatrixRandomDistributionDescriptor *)d
{
    if ((self = [super initWithDevice:device type:type seed:seed distribution:d]))
        for (unsigned i = 0, *s = _states.contents; i < Generators; i++) s[i * 4 + 3] = i;
    return self;
}
/* (The counters are kept with their highest byte first.) */
- (instancetype)initWithCoder:(NSCoder *)c device:(id<MTLDevice>)device
{
    if ((self = [super initWithCoder:c device:device])) {
        NSUInteger length = 0;
        const uint8_t *b = [c decodeBytesForKey:@"kMPSParallelRandomCountersArrayKey" returnedLength:&length];
        MPSRequire(b && length == self.lengthOfStates, "the archive has no counters");
        for (uint32_t i = 0, *s = _states.contents; i < length / 4; i++) s[i] = OSReadBigInt32(b, i * 4);
    }
    return self;
}
- (void)encodeWithCoder:(NSCoder *)c
{
    [super encodeWithCoder:c];
    NSMutableData *d = [NSMutableData dataWithLength:self.lengthOfStates];
    for (uint32_t i = 0, *s = _states.contents; i < d.length / 4; i++) OSWriteBigInt32(d.mutableBytes, i * 4, s[i]);
    [c encodeBytes:d.bytes length:d.length forKey:@"kMPSParallelRandomCountersArrayKey"];
}
- (void)draw:(id<MTLCommandBuffer>)buffer work:(MPSMatrixWork)w to:(FinchMPSPart *)to
{
    const uint32_t key[] = {(uint32_t)_seed, (uint32_t)(_seed >> 32)};
    FinchMPSMatrixRun(self, buffer, @"philox", &w, @[to, _states, [NSData dataWithBytes:key length:sizeof key]], w.inner, 1, 1);
    FinchMPSMatrixRun(self, buffer, @"philoxNext", &w, @[_states], Generators, 1, 1);
}
@end

@implementation MPSMatrixRandomMTGP32
INITS
enum { Twisters = 16, Words = 351 };
- (NSUInteger)lengthOfStates { return Twisters * (Words + 1) * 4; }
- (instancetype)initWithDevice:(id<MTLDevice>)device type:(MPSDataType)type seed:(NSUInteger)seed distribution:(MPSMatrixRandomDistributionDescriptor *)d
{
    if ((self = [super initWithDevice:device type:type seed:seed distribution:d]))
        /* As its author seeds it, with a number of 32 bits. */
        for (int g = 0; g < Twisters; g++) {
            uint32_t *s = (uint32_t *)_states.contents + g * (Words + 1), hidden = MPSTwisters[g].table[4] ^ MPSTwisters[g].table[8] << 16, t = hidden;
            t += t >> 16, t += t >> 8;
            memset(s, t & 255, Words * 4);
            s[0] = (uint32_t)(seed ^ seed >> 32), s[1] = hidden, s[Words] = 0;
            for (uint32_t i = 1; i < Words; i++) s[i] ^= 1812433253u * (s[i - 1] ^ s[i - 1] >> 30) + i;
        }
    return self;
}
- (instancetype)initWithCoder:(NSCoder *)c device:(id<MTLDevice>)device
{
    if ((self = [super initWithCoder:c device:device])) {
        NSUInteger length = 0;
        const uint8_t *b = [c decodeBytesForKey:@"Finch.twisters" returnedLength:&length];
        MPSRequire(b && length == self.lengthOfStates, "the archive isn't one of Finch's");
        memcpy(_states.contents, b, length);
        for (int g = 0; g < Twisters; g++) MPSRequire(((uint32_t *)_states.contents)[g * (Words + 1) + Words] < Words, "the archive is damaged");
    }
    return self;
}
- (void)encodeWithCoder:(NSCoder *)c
{
    [super encodeWithCoder:c];
    [c encodeBytes:_states.contents length:_states.length forKey:@"Finch.twisters"];
}
/* (The processor and the GPU share it: once the command buffer has run it's there.) */
- (void)synchronizeStateOnCommandBuffer:(id<MTLCommandBuffer>)buffer {}
- (void)draw:(id<MTLCommandBuffer>)buffer work:(MPSMatrixWork)w to:(FinchMPSPart *)to
{
    FinchMPSMatrixRun(self, buffer, @"twister", &w, @[to, _states, [NSData dataWithBytes:MPSTwisters length:sizeof MPSTwisters]], Twisters, 1, 1);
}
@end
