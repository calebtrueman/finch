// SPDX-License-Identifier: MIT OR Apache-2.0
// The bases of filters with one source and with two.
#import "MPSImageFinch.h"
#import <mach-o/getsect.h>

extern const struct mach_header_64 _mh_dylib_header;
static FinchMPSKernels *
kernels(void)
{
    static FinchMPSKernels *all;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
      unsigned long n = 0;
      const uint8_t *bytes = getsectiondata(&_mh_dylib_header, "__TEXT", "__metallib", &n);
      all = [[FinchMPSKernels alloc] initWithBytes:bytes length:n];
    });
    return all;
}

void
FinchMPSRun(MPSKernel *k, id<MTLCommandBuffer> buffer, NSString *name, NSArray *textures, const MPSWork *w, NSArray *buffers, id<MTLSamplerState> sampler, MTLSize threads)
{
    [kernels() run:name on:buffer label:k.label ?: NSStringFromClass(k.class) textures:textures work:w length:sizeof *w buffers:buffers sampler:sampler threads:threads];
}

/* --- shared --- */

NSUInteger
FinchMPSChannels(MTLPixelFormat f)
{
    switch (f) {
    case MTLPixelFormatA8Unorm: case MTLPixelFormatR8Unorm: case MTLPixelFormatR8Unorm_sRGB: case MTLPixelFormatR8Snorm: case MTLPixelFormatR16Unorm: case MTLPixelFormatR16Snorm:
    case MTLPixelFormatR16Float: case MTLPixelFormatR32Float: case MTLPixelFormatDepth16Unorm: case MTLPixelFormatDepth32Float: return 1;
    case MTLPixelFormatRG8Unorm: case MTLPixelFormatRG8Unorm_sRGB: case MTLPixelFormatRG8Snorm: case MTLPixelFormatRG16Unorm: case MTLPixelFormatRG16Snorm: case MTLPixelFormatRG16Float:
    case MTLPixelFormatRG32Float: return 2;
    case MTLPixelFormatB5G6R5Unorm: case MTLPixelFormatRG11B10Float: case MTLPixelFormatRGB9E5Float: case MTLPixelFormatBGR10_XR: case MTLPixelFormatBGR10_XR_sRGB: return 3;
    default: return 4;
    }
}
MPSLook
FinchMPSLook(id<MTLTexture> t, MPSOffset o, MPSImageEdgeMode mode)
{
    return (MPSLook){.offset = {(int)o.x, (int)o.y}, .clamps = mode == MPSImageEdgeModeClamp, .opaque = FinchMPSChannels(t.pixelFormat) < 4 && t.pixelFormat != MTLPixelFormatA8Unorm};
}
id<MTLTexture>
FinchMPSBetween(id<MTLCommandBuffer> buffer, NSUInteger width, NSUInteger height)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA32Float width:width height:height mipmapped:NO];
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite, d.storageMode = MTLStorageModePrivate;
    return [[FinchMPSPool poolOf:buffer] textureOf:d];
}
void FinchMPSDone(id<MTLCommandBuffer> buffer, id<MTLResource> r) { [[FinchMPSPool poolOf:buffer] giveBack:r]; }

void
FinchMPSRegionTo(NSCoder *c, NSString *prefix, MTLRegion r)
{
    const NSUInteger all[] = {r.origin.x, r.origin.y, r.origin.z, r.size.width, r.size.height, r.size.depth};
    for (int i = 0; i < 6; i++) [c encodeInteger:(NSInteger)all[i] forKey:[prefix stringByAppendingString:@[@".origin.x", @".origin.y", @".origin.z", @".size.width", @".size.height", @".size.depth"][i]]];
}
MTLRegion
FinchMPSRegionFrom(NSCoder *c, NSString *prefix)
{
    NSUInteger all[6];
    for (int i = 0; i < 6; i++) all[i] = (NSUInteger)[c decodeIntegerForKey:[prefix stringByAppendingString:@[@".origin.x", @".origin.y", @".origin.z", @".size.width", @".size.height", @".size.depth"][i]]];
    return MTLRegionMake3D(all[0], all[1], all[2], all[3], all[4], all[5]);
}
static void
offsetTo(NSCoder *c, NSString *prefix, MPSOffset o)
{
    [c encodeInteger:o.x forKey:[prefix stringByAppendingString:@".x"]], [c encodeInteger:o.y forKey:[prefix stringByAppendingString:@".y"]], [c encodeInteger:o.z forKey:[prefix stringByAppendingString:@".z"]];
}
static MPSOffset
offsetFrom(NSCoder *c, NSString *prefix)
{
    return (MPSOffset){[c decodeIntegerForKey:[prefix stringByAppendingString:@".x"]], [c decodeIntegerForKey:[prefix stringByAppendingString:@".y"]], [c decodeIntegerForKey:[prefix stringByAppendingString:@".z"]]};
}

/* The part of a clip that's in what it clips. */
MTLRegion
FinchMPSWithin(MTLRegion clip, MTLSize size)
{
    const NSUInteger whole[3] = {size.width, size.height, size.depth};
    NSUInteger at[3] = {clip.origin.x, clip.origin.y, clip.origin.z}, n[3] = {clip.size.width, clip.size.height, clip.size.depth};
    for (int i = 0; i < 3; i++) at[i] = MIN(at[i], whole[i]), n[i] = MIN(n[i], whole[i] - at[i]);
    return MTLRegionMake3D(at[0], at[1], at[2], n[0], n[1], n[2]);
}
id<MTLTexture>
FinchMPSSlice(id<MTLTexture> t, NSUInteger i, NSUInteger level)
{
    return t.textureType == MTLTextureType2D && t.mipmapLevelCount == 1 ? t : [t newTextureViewWithPixelFormat:t.pixelFormat textureType:MTLTextureType2D levels:NSMakeRange(level, 1) slices:NSMakeRange(i, 1)];
}
static MPSRegion
regionFor(MPSOffset offset, MTLRegion clip, MTLSize size, MPSOffset reach)
{
    MTLRegion r = FinchMPSWithin(clip, size);
    return (MPSRegion){{offset.x - reach.x, offset.y - reach.y, offset.z}, {(double)r.size.width + 2 * reach.x, (double)r.size.height + 2 * reach.y, r.size.depth}};
}
static void
check(MPSKernel *k, id<MTLCommandBuffer> buffer, id<MTLTexture> from, id<MTLTexture> to)
{
    MPSRequire(buffer && from && to, "there must be a command buffer, a source and a destination");
    for (id<MTLTexture> t in @[from, to]) MPSRequire(t.textureType == MTLTextureType2D || t.textureType == MTLTextureType2DArray, "textures must be 2D or 2D arrays");
    MPSRequire(!from.usage || from.usage & MTLTextureUsageShaderRead, "the source must have MTLTextureUsageShaderRead");
    MPSRequire(!to.usage || to.usage & MTLTextureUsageShaderWrite, "the destination must have MTLTextureUsageShaderWrite");
}
/* --- one source --- */

@implementation MPSUnaryImageKernel
@synthesize offset = _offset, clipRect = _clipRect, edgeMode = _edgeMode;
- (instancetype)initWithDevice:(id<MTLDevice>)device
{
    if ((self = [super initWithDevice:device])) _clipRect = MPSRectNoClip;
    return self;
}
- (instancetype)initWithCoder:(NSCoder *)c device:(id<MTLDevice>)device
{
    if ((self = [super initWithCoder:c device:device]))
        _clipRect = FinchMPSRegionFrom(c, @"MPSImageUnaryKernel.clipRect"), _offset = offsetFrom(c, @"MPSImageUnaryKernel.offset"), _edgeMode = (MPSImageEdgeMode)[c decodeIntegerForKey:@"MPSImageUnaryKernel.edgeMode"];
    return self;
}
- (void)encodeWithCoder:(NSCoder *)c
{
    [super encodeWithCoder:c];
    FinchMPSRegionTo(c, @"MPSImageUnaryKernel.clipRect", _clipRect), offsetTo(c, @"MPSImageUnaryKernel.offset", _offset);
    [c encodeInteger:(NSInteger)_edgeMode forKey:@"MPSImageUnaryKernel.edgeMode"];
}
/* (A filter without a plain initializer copies itself through its archive's names: all it has is there.) */
- (instancetype)copyWithZone:(NSZone *)zone device:(id<MTLDevice>)device
{
    NSKeyedArchiver *a = [[NSKeyedArchiver alloc] initRequiringSecureCoding:YES];
    [self encodeWithCoder:a], [a finishEncoding];
    MPSKeyedUnarchiver *u = [[MPSKeyedUnarchiver alloc] initForReadingFromData:a.encodedData device:device ?: self.device error:NULL];
    MPSUnaryImageKernel *k = [[[self class] allocWithZone:zone] initWithCoder:u device:device ?: self.device];
    [u finishDecoding];
    return k;
}
- (MPSOffset)reach { return (MPSOffset){0, 0, 0}; }
- (MPSRegion)sourceRegionForDestinationSize:(MTLSize)size { return regionFor(_offset, _clipRect, size, self.reach); }
- (void)filter:(id<MTLCommandBuffer>)buffer from:(id<MTLTexture>)from to:(id<MTLTexture>)to work:(MPSWork)w
{
    MPSRequire(NO, "%s does not say what it does", object_getClassName(self));
}
- (BOOL)worksInPlace { return NO; }
- (void)encodeToCommandBuffer:(id<MTLCommandBuffer>)buffer sourceTexture:(id<MTLTexture>)from destinationTexture:(id<MTLTexture>)to
{
    MPSRequire(from != to, "the source and the destination may not be the same texture");
    [self encode:buffer from:from to:to];
}
- (void)encode:(id<MTLCommandBuffer>)buffer from:(id<MTLTexture>)from to:(id<MTLTexture>)to
{
    check(self, buffer, from, to);
    MTLRegion r = FinchMPSWithin(_clipRect, MTLSizeMake(to.width, to.height, to.arrayLength));
    if (!r.size.width || !r.size.height) return;
    MPSWork w = {.origin = {(unsigned)r.origin.x, (unsigned)r.origin.y}, .size = {(unsigned)r.size.width, (unsigned)r.size.height}, .step = {1, 1}, .step2 = {1, 1}};
    for (NSUInteger i = 0; i < r.size.depth; i++) {
        NSInteger z = _offset.z + (NSInteger)i;
        if (z < 0 || z >= (NSInteger)from.arrayLength) break;
        id<MTLTexture> one = FinchMPSSlice(from, (NSUInteger)z, 0);
        w.first = FinchMPSLook(one, _offset, _edgeMode);
        [self filter:buffer from:one to:FinchMPSSlice(to, r.origin.z + i, 0) work:w];
    }
}
- (void)encodeToCommandBuffer:(id<MTLCommandBuffer>)buffer sourceImage:(MPSImage *)from destinationImage:(MPSImage *)to
{
    [self encodeToCommandBuffer:buffer sourceTexture:from.texture destinationTexture:to.texture];
    FinchMPSWasRead(from);
}
- (BOOL)encodeToCommandBuffer:(id<MTLCommandBuffer>)buffer inPlaceTexture:(__strong id<MTLTexture> *)texture fallbackCopyAllocator:(MPSCopyAllocator)allocator
{
    id<MTLTexture> t = *texture, other = t;
    if (!self.worksInPlace && !(other = allocator ? allocator(self, buffer, t) : nil)) return NO;
    [self encode:buffer from:t to:other], *texture = other;
    return YES;
}

- (void)run:(NSString *)name on:(id<MTLCommandBuffer>)buffer textures:(NSArray *)textures work:(const MPSWork *)w buffers:(NSArray *)buffers sampler:(id<MTLSamplerState>)s threads:(MTLSize)threads
{
    FinchMPSRun(self, buffer, name, textures, w, buffers, s, threads);
}
- (void)run:(NSString *)name on:(id<MTLCommandBuffer>)buffer textures:(NSArray *)textures work:(const MPSWork *)w buffers:(NSArray *)buffers
{
    [self run:name on:buffer textures:textures work:w buffers:buffers sampler:nil threads:MTLSizeMake(w->size.x, w->size.y, 1)];
}
- (void)twice:(NSString *)name on:(id<MTLCommandBuffer>)buffer from:(id<MTLTexture>)from to:(id<MTLTexture>)to work:(MPSWork)w rows:(NSArray *)rows columns:(NSArray *)columns
{
    /* The rows above and below that the columns look at are made too. */
    int above = w.radius2;
    id<MTLTexture> between = FinchMPSBetween(buffer, w.size.x, w.size.y + 2 * (unsigned)above);
    MPSWork first = w, second = w;
    float added = w.a;
    first.origin = (simd_uint2){0, 0}, first.size.y = (unsigned)between.height, first.first.offset.y -= above, first.along = (simd_int2){1, 0}, first.radius2 = 0, first.a = 0;
    second.first = (MPSLook){.offset = {0, above}}, second.along = (simd_int2){0, 1}, second.radius = columns ? 0 : above, second.a = added;
    [self run:name on:buffer textures:@[from, between] work:&first buffers:rows];
    [self run:name on:buffer textures:@[between, to] work:&second buffers:columns];
    FinchMPSDone(buffer, between);
}
@end

/* --- two sources --- */

@interface MPSBinaryImageKernel (Finch)
- (void)filter:(id<MTLCommandBuffer>)buffer from:(id<MTLTexture>)first and:(id<MTLTexture>)second to:(id<MTLTexture>)to work:(MPSWork)w;
@end
@implementation MPSBinaryImageKernel
@synthesize primaryOffset = _primaryOffset, secondaryOffset = _secondaryOffset, primaryEdgeMode = _primaryEdgeMode, secondaryEdgeMode = _secondaryEdgeMode, clipRect = _clipRect;
- (instancetype)initWithDevice:(id<MTLDevice>)device
{
    if ((self = [super initWithDevice:device])) _clipRect = MPSRectNoClip;
    return self;
}
- (instancetype)initWithCoder:(NSCoder *)c device:(id<MTLDevice>)device
{
    if ((self = [super initWithCoder:c device:device])) {
        _clipRect = FinchMPSRegionFrom(c, @"MPSImageBinaryKernel.clipRect");
        _primaryOffset = offsetFrom(c, @"MPSImageBinaryKernel.offset1"), _secondaryOffset = offsetFrom(c, @"MPSImageBinaryKernel.offset2");
        _primaryEdgeMode = (MPSImageEdgeMode)[c decodeIntegerForKey:@"MPSImageBinaryKernel.edgeMode1"], _secondaryEdgeMode = (MPSImageEdgeMode)[c decodeIntegerForKey:@"MPSImageBinaryKernel.edgeMode2"];
    }
    return self;
}
- (void)encodeWithCoder:(NSCoder *)c
{
    [super encodeWithCoder:c];
    FinchMPSRegionTo(c, @"MPSImageBinaryKernel.clipRect", _clipRect);
    offsetTo(c, @"MPSImageBinaryKernel.offset1", _primaryOffset), offsetTo(c, @"MPSImageBinaryKernel.offset2", _secondaryOffset);
    [c encodeInteger:(NSInteger)_primaryEdgeMode forKey:@"MPSImageBinaryKernel.edgeMode1"], [c encodeInteger:(NSInteger)_secondaryEdgeMode forKey:@"MPSImageBinaryKernel.edgeMode2"];
}
- (instancetype)copyWithZone:(NSZone *)zone device:(id<MTLDevice>)device
{
    MPSBinaryImageKernel *k = [super copyWithZone:zone device:device];
    k->_primaryOffset = _primaryOffset, k->_secondaryOffset = _secondaryOffset, k->_primaryEdgeMode = _primaryEdgeMode, k->_secondaryEdgeMode = _secondaryEdgeMode, k->_clipRect = _clipRect;
    return k;
}
- (MPSRegion)primarySourceRegionForDestinationSize:(MTLSize)size { return regionFor(_primaryOffset, _clipRect, size, (MPSOffset){0, 0, 0}); }
- (MPSRegion)secondarySourceRegionForDestinationSize:(MTLSize)size { return regionFor(_secondaryOffset, _clipRect, size, (MPSOffset){0, 0, 0}); }
- (void)filter:(id<MTLCommandBuffer>)buffer from:(id<MTLTexture>)first and:(id<MTLTexture>)second to:(id<MTLTexture>)to work:(MPSWork)w
{
    MPSRequire(NO, "%s does not say what it does", object_getClassName(self));
}
- (void)encodeToCommandBuffer:(id<MTLCommandBuffer>)buffer primaryTexture:(id<MTLTexture>)first secondaryTexture:(id<MTLTexture>)second destinationTexture:(id<MTLTexture>)to
{
    check(self, buffer, first, to), check(self, buffer, second, to);
    MPSRequire(first != to && second != to, "a source and the destination may not be the same texture");
    MTLRegion r = FinchMPSWithin(_clipRect, MTLSizeMake(to.width, to.height, to.arrayLength));
    if (!r.size.width || !r.size.height) return;
    MPSWork w = {.origin = {(unsigned)r.origin.x, (unsigned)r.origin.y}, .size = {(unsigned)r.size.width, (unsigned)r.size.height}, .step = {1, 1}, .step2 = {1, 1}};
    for (NSUInteger i = 0; i < r.size.depth; i++) {
        NSInteger y = _primaryOffset.z + (NSInteger)i, z = _secondaryOffset.z + (NSInteger)i;
        if (y < 0 || z < 0 || y >= (NSInteger)first.arrayLength || z >= (NSInteger)second.arrayLength) break;
        id<MTLTexture> a = FinchMPSSlice(first, (NSUInteger)y, 0), b = FinchMPSSlice(second, (NSUInteger)z, 0);
        w.first = FinchMPSLook(a, _primaryOffset, _primaryEdgeMode), w.second = FinchMPSLook(b, _secondaryOffset, _secondaryEdgeMode);
        [self filter:buffer from:a and:b to:FinchMPSSlice(to, r.origin.z + i, 0) work:w];
    }
}
- (void)encodeToCommandBuffer:(id<MTLCommandBuffer>)buffer primaryImage:(MPSImage *)first secondaryImage:(MPSImage *)second destinationImage:(MPSImage *)to
{
    [self encodeToCommandBuffer:buffer primaryTexture:first.texture secondaryTexture:second.texture destinationTexture:to.texture];
    FinchMPSWasRead(first), FinchMPSWasRead(second);
}
- (BOOL)encodeToCommandBuffer:(id<MTLCommandBuffer>)buffer first:(id<MTLTexture>)first second:(id<MTLTexture>)second place:(__strong id<MTLTexture> *)place allocator:(MPSCopyAllocator)allocator
{
    id<MTLTexture> t = *place, other = allocator ? allocator(self, buffer, t) : nil;        /* (none works in place, on macOS either) */
    if (!other) return NO;
    [self encodeToCommandBuffer:buffer primaryTexture:first ?: t secondaryTexture:second ?: t destinationTexture:other], *place = other;
    return YES;
}
- (BOOL)encodeToCommandBuffer:(id<MTLCommandBuffer>)buffer primaryTexture:(id<MTLTexture>)first inPlaceSecondaryTexture:(__strong id<MTLTexture> *)second fallbackCopyAllocator:(MPSCopyAllocator)allocator
{
    return [self encodeToCommandBuffer:buffer first:first second:nil place:second allocator:allocator];
}
- (BOOL)encodeToCommandBuffer:(id<MTLCommandBuffer>)buffer inPlacePrimaryTexture:(__strong id<MTLTexture> *)first secondaryTexture:(id<MTLTexture>)second fallbackCopyAllocator:(MPSCopyAllocator)allocator
{
    return [self encodeToCommandBuffer:buffer first:nil second:second place:first allocator:allocator];
}
@end

@implementation MPSImageArithmetic {
@protected
    int _operation;
}
@synthesize primaryScale = _primaryScale, secondaryScale = _secondaryScale, bias = _bias, primaryStrideInPixels = _primaryStrideInPixels, secondaryStrideInPixels = _secondaryStrideInPixels,
            minimumValue = _minimumValue, maximumValue = _maximumValue;
- (instancetype)initWithDevice:(id<MTLDevice>)device operation:(int)operation
{
    if ((self = [super initWithDevice:device])) {
        _operation = operation, _primaryScale = _secondaryScale = 1, _minimumValue = -INFINITY, _maximumValue = INFINITY;
        _primaryStrideInPixels = _secondaryStrideInPixels = MTLSizeMake(1, 1, 1);
    }
    return self;
}
- (instancetype)initWithCoder:(NSCoder *)c device:(id<MTLDevice>)device
{
    if ((self = [super initWithCoder:c device:device])) {
        _operation = [c decodeIntForKey:@"MPSArithmetic.arithmeticType"];
        _primaryScale = [c decodeFloatForKey:@"MPSArithmetic.primaryScale"], _secondaryScale = [c decodeFloatForKey:@"MPSArithmetic.secondaryScale"], _bias = [c decodeFloatForKey:@"MPSArithmetic.bias"];
        _minimumValue = [c decodeFloatForKey:@"MPSArithmetic.minimumValue"], _maximumValue = [c decodeFloatForKey:@"MPSArithmetic.maximumValue"];
#define STRIDE(s) MTLSizeMake((NSUInteger)[c decodeIntegerForKey:@"MPSArithmetic." s "X"], (NSUInteger)[c decodeIntegerForKey:@"MPSArithmetic." s "Y"], (NSUInteger)[c decodeIntegerForKey:@"MPSArithmetic." s "Z"])
        _primaryStrideInPixels = STRIDE("primaryStrideInPixels"), _secondaryStrideInPixels = STRIDE("secondaryStrideInPixels");
    }
    return self;
}
- (void)encodeWithCoder:(NSCoder *)c
{
    [super encodeWithCoder:c];
    [c encodeInt:_operation forKey:@"MPSArithmetic.arithmeticType"];
    [c encodeFloat:_primaryScale forKey:@"MPSArithmetic.primaryScale"], [c encodeFloat:_secondaryScale forKey:@"MPSArithmetic.secondaryScale"], [c encodeFloat:_bias forKey:@"MPSArithmetic.bias"];
    [c encodeFloat:_minimumValue forKey:@"MPSArithmetic.minimumValue"], [c encodeFloat:_maximumValue forKey:@"MPSArithmetic.maximumValue"];
#define KEEP(s, v) [c encodeInteger:(NSInteger)v.width forKey:@"MPSArithmetic." s "X"], [c encodeInteger:(NSInteger)v.height forKey:@"MPSArithmetic." s "Y"], [c encodeInteger:(NSInteger)v.depth forKey:@"MPSArithmetic." s "Z"]
    KEEP("primaryStrideInPixels", _primaryStrideInPixels), KEEP("secondaryStrideInPixels", _secondaryStrideInPixels);
}
- (instancetype)copyWithZone:(NSZone *)zone device:(id<MTLDevice>)device
{
    MPSImageArithmetic *k = [super copyWithZone:zone device:device];
    k->_primaryScale = _primaryScale, k->_secondaryScale = _secondaryScale, k->_bias = _bias, k->_minimumValue = _minimumValue, k->_maximumValue = _maximumValue;
    k->_primaryStrideInPixels = _primaryStrideInPixels, k->_secondaryStrideInPixels = _secondaryStrideInPixels;
    return k;
}
- (void)filter:(id<MTLCommandBuffer>)buffer from:(id<MTLTexture>)first and:(id<MTLTexture>)second to:(id<MTLTexture>)to work:(MPSWork)w
{
    w.op = _operation, w.a = _primaryScale, w.b = _secondaryScale, w.c = _bias, w.low = _minimumValue, w.high = _maximumValue;
    w.step = (simd_uint2){(unsigned)_primaryStrideInPixels.width, (unsigned)_primaryStrideInPixels.height}, w.step2 = (simd_uint2){(unsigned)_secondaryStrideInPixels.width, (unsigned)_secondaryStrideInPixels.height};
    FinchMPSRun(self, buffer, @"arithmetic", @[first, second, to], &w, nil, nil, MTLSizeMake(w.size.x, w.size.y, 1));
}
@end
#define ARITHMETIC(Name, n) \
    @implementation Name \
    -(instancetype)initWithDevice : (id<MTLDevice>)device { return [super initWithDevice:device operation:n]; } \
    @end
ARITHMETIC(MPSImageAdd, 0)
ARITHMETIC(MPSImageSubtract, 1)
ARITHMETIC(MPSImageMultiply, 2)
ARITHMETIC(MPSImageDivide, 3)
