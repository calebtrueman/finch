// SPDX-License-Identifier: MIT OR Apache-2.0
// Images of any number of channels: four to a texel, the next four in the next slice, and one image's slices after another's.
#import "MPSFinch.h"

static const struct { MTLPixelFormat format; uint8_t kind, components, size; BOOL plain; } formats[] = {
    /* plain: what a descriptor of that many channels gets */
    {MTLPixelFormatR8Unorm, MPSImageFeatureChannelFormatUnorm8, 1, 1, YES}, {MTLPixelFormatRG8Unorm, MPSImageFeatureChannelFormatUnorm8, 2, 2, YES}, {MTLPixelFormatRGBA8Unorm, MPSImageFeatureChannelFormatUnorm8, 4, 4, YES},
    {MTLPixelFormatRGBA8Unorm_sRGB, MPSImageFeatureChannelFormatUnorm8, 4, 4, NO}, {MTLPixelFormatBGRA8Unorm, MPSImageFeatureChannelFormatUnorm8, 4, 4, NO}, {MTLPixelFormatBGRA8Unorm_sRGB, MPSImageFeatureChannelFormatUnorm8, 4, 4, NO},
    {MTLPixelFormatR16Unorm, MPSImageFeatureChannelFormatUnorm16, 1, 2, YES}, {MTLPixelFormatRG16Unorm, MPSImageFeatureChannelFormatUnorm16, 2, 4, YES}, {MTLPixelFormatRGBA16Unorm, MPSImageFeatureChannelFormatUnorm16, 4, 8, YES},
    {MTLPixelFormatR16Float, MPSImageFeatureChannelFormatFloat16, 1, 2, YES}, {MTLPixelFormatRG16Float, MPSImageFeatureChannelFormatFloat16, 2, 4, YES}, {MTLPixelFormatRGBA16Float, MPSImageFeatureChannelFormatFloat16, 4, 8, YES},
    {MTLPixelFormatR32Float, MPSImageFeatureChannelFormatFloat32, 1, 4, YES}, {MTLPixelFormatRG32Float, MPSImageFeatureChannelFormatFloat32, 2, 8, YES}, {MTLPixelFormatRGBA32Float, MPSImageFeatureChannelFormatFloat32, 4, 16, YES},
};
enum { Formats = sizeof formats / sizeof *formats };
static int
find(MTLPixelFormat format)
{
    for (int i = 0; i < Formats; i++)
        if (formats[i].format == format) return i;
    return -1;
}
static NSUInteger slicesFor(NSUInteger channels) { return (channels + 3) / 4; }

@implementation MPSImageDescriptor
@synthesize width = _width, height = _height, featureChannels = _featureChannels, numberOfImages = _numberOfImages, channelFormat = _channelFormat, cpuCacheMode = _cpuCacheMode,
            storageMode = _storageMode, usage = _usage;
- (instancetype)init
{
    if ((self = [super init])) {
        _width = _height = _featureChannels = _numberOfImages = 1, _channelFormat = MPSImageFeatureChannelFormatFloat16;
        _storageMode = MTLStorageModeManaged, _usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    }
    return self;
}
+ (instancetype)imageDescriptorWithChannelFormat:(MPSImageFeatureChannelFormat)format width:(NSUInteger)width height:(NSUInteger)height featureChannels:(NSUInteger)channels
{
    return [self imageDescriptorWithChannelFormat:format width:width height:height featureChannels:channels numberOfImages:1
                                            usage:MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite | MTLTextureUsagePixelFormatView];
}
+ (instancetype)imageDescriptorWithChannelFormat:(MPSImageFeatureChannelFormat)format width:(NSUInteger)width height:(NSUInteger)height featureChannels:(NSUInteger)channels
                                  numberOfImages:(NSUInteger)images usage:(MTLTextureUsage)usage
{
    MPSImageDescriptor *d = [self new];
    d->_width = width, d->_height = height, d->_featureChannels = channels, d->_numberOfImages = images, d->_channelFormat = format, d->_usage = usage;
    return d;
}
- (MTLPixelFormat)pixelFormat
{
    NSUInteger n = _featureChannels > 2 ? 4 : _featureChannels;
    for (int i = 0; i < Formats; i++)
        if (formats[i].plain && formats[i].kind == _channelFormat && formats[i].components == n) return formats[i].format;
    return MTLPixelFormatInvalid;
}
/* (Without the cache mode, as macOS's.) */
- (instancetype)copyWithZone:(NSZone *)zone
{
    MPSImageDescriptor *d = [[[self class] allocWithZone:zone] init];
    d->_width = _width, d->_height = _height, d->_featureChannels = _featureChannels, d->_numberOfImages = _numberOfImages, d->_channelFormat = _channelFormat;
    d->_storageMode = _storageMode, d->_usage = _usage;
    return d;
}
- (MTLTextureDescriptor *)texture
{
    NSUInteger slices = slicesFor(_featureChannels) * _numberOfImages;
    MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:self.pixelFormat width:_width height:_height mipmapped:NO];
    if (slices > 1) t.textureType = MTLTextureType2DArray, t.arrayLength = slices;
    t.storageMode = _storageMode, t.cpuCacheMode = _cpuCacheMode, t.usage = _usage;
    return t;
}
@end
@interface MPSImageDescriptor (Finch)
- (MTLTextureDescriptor *)texture;
@end

@interface FinchMPSImageAllocator : NSObject <MPSImageAllocator>
@property BOOL temporary;
@end
@implementation FinchMPSImageAllocator
+ (BOOL)supportsSecureCoding { return YES; }
- (instancetype)initWithCoder:(NSCoder *)coder
{
    if ((self = [super init])) _temporary = [coder decodeBoolForKey:@"temporary"];
    return self;
}
- (void)encodeWithCoder:(NSCoder *)coder { [coder encodeBool:_temporary forKey:@"temporary"]; }
- (MPSImage *)imageForCommandBuffer:(id<MTLCommandBuffer>)buffer imageDescriptor:(MPSImageDescriptor *)d kernel:(MPSKernel *)kernel
{
    if (!_temporary) return [[MPSImage alloc] initWithDevice:buffer.device imageDescriptor:d];
    d = [d copy], d.storageMode = MTLStorageModePrivate;
    return [MPSTemporaryImage temporaryImageWithCommandBuffer:buffer imageDescriptor:d];
}
- (MPSImageBatch *)imageBatchForCommandBuffer:(id<MTLCommandBuffer>)buffer imageDescriptor:(MPSImageDescriptor *)d kernel:(MPSKernel *)kernel count:(NSUInteger)count
{
    NSMutableArray *all = [NSMutableArray new];
    for (NSUInteger i = 0; i < count; i++) [all addObject:[self imageForCommandBuffer:buffer imageDescriptor:d kernel:kernel]];
    return all;
}
@end
static id<MPSImageAllocator>
allocator(BOOL temporary)
{
    static FinchMPSImageAllocator *both[2];
    static dispatch_once_t once;
    dispatch_once(&once, ^{
      for (int i = 0; i < 2; i++) both[i] = [FinchMPSImageAllocator new], both[i].temporary = i;
    });
    return both[temporary];
}

@implementation MPSImage {
@protected
    id<MTLTexture> _texture;               /* made when first asked for */
    MTLTextureDescriptor *_descriptor;     /* for that */
    int _format;
    NSRange _slices;                       /* of the parent's texture */
}
@synthesize device = _device, width = _width, height = _height, featureChannels = _featureChannels, numberOfImages = _numberOfImages, textureType = _textureType, usage = _usage, label = _label,
            parent = _parent;
+ (id<MPSImageAllocator>)defaultAllocator { return allocator(NO); }

- (void)take:(MTLTextureDescriptor *)t channels:(NSUInteger)channels device:(id<MTLDevice>)device
{
    _format = find(t.pixelFormat);
    MPSRequire(_format >= 0, "pixel format %lu is not one of an image's", t.pixelFormat);
    MPSRequire(t.textureType == MTLTextureType2D || t.textureType == MTLTextureType2DArray, "the texture must be 2D or a 2D array");
    MPSRequire(channels, "featureChannels may not be 0");
    NSUInteger each = formats[_format].components;
    MPSRequire(channels <= 2 ? channels == each || each == 4 : each == 4, "%lu channels don't fit a texture of %lu components", channels, each);
    NSUInteger slices = slicesFor(channels);
    MPSRequire(t.arrayLength % slices == 0, "an array of %lu does not hold whole images of %lu slices", t.arrayLength, slices);
    _device = device, _width = t.width, _height = t.height, _textureType = t.textureType, _usage = t.usage, _featureChannels = channels, _numberOfImages = t.arrayLength / slices;
}
- (instancetype)initWithDevice:(id<MTLDevice>)device imageDescriptor:(const MPSImageDescriptor *)d
{
    MPSRequire(device && d, "there must be a device and a descriptor");
    if ((self = [super init])) {
        _descriptor = ((MPSImageDescriptor *)d).texture;
        [self take:_descriptor channels:((MPSImageDescriptor *)d).featureChannels device:device];
    }
    return self;
}
- (instancetype)initWithTexture:(id<MTLTexture>)texture featureChannels:(NSUInteger)channels
{
    MPSRequire(texture, "texture may not be nil");
    if ((self = [super init])) {
        _texture = texture;
        [self take:(MTLTextureDescriptor *)texture channels:channels device:texture.device];       /* (it answers to the same names) */
    }
    return self;
}
- (instancetype)initWithParentImage:(MPSImage *)parent sliceRange:(NSRange)range featureChannels:(NSUInteger)channels
{
    MPSRequire(parent, "parent may not be nil");
    NSUInteger all = slicesFor(parent.featureChannels) * parent.numberOfImages;
    MPSRequire(range.length && NSMaxRange(range) <= all, "slices %lu to %lu are not in an image of %lu", range.location, NSMaxRange(range), all);
    MPSRequire(channels && range.length % slicesFor(channels) == 0, "%lu slices are not whole images of %lu channels", range.length, channels);
    if ((self = [super init])) {
        _parent = parent, _slices = range, _format = parent->_format, _device = parent.device, _width = parent.width, _height = parent.height, _usage = parent.usage;
        _textureType = range.length > 1 ? MTLTextureType2DArray : MTLTextureType2D, _featureChannels = channels, _numberOfImages = range.length / slicesFor(channels);
    }
    return self;
}
- (MPSImageBatch *)batchRepresentationWithSubRange:(NSRange)range
{
    MPSRequire(NSMaxRange(range) <= _numberOfImages, "images %lu to %lu are not among %lu", range.location, NSMaxRange(range), _numberOfImages);
    if (_numberOfImages == 1 && range.length == 1) return @[self];
    NSMutableArray *all = [NSMutableArray new];
    NSUInteger slices = slicesFor(_featureChannels);
    for (NSUInteger i = range.location; i < NSMaxRange(range); i++) {
        MPSImage *one = [[MPSImage alloc] initWithParentImage:self sliceRange:NSMakeRange(i * slices, slices) featureChannels:_featureChannels];
        if (self.label) one.label = [NSString stringWithFormat:@"sub-image of %p %@", (void *)self, self.label];
        [all addObject:one];
    }
    return all;
}
- (MPSImageBatch *)batchRepresentation { return [self batchRepresentationWithSubRange:NSMakeRange(0, _numberOfImages)]; }
- (MPSImage *)subImageWithFeatureChannelRange:(NSRange)range
{
    MPSRequire(range.location % 4 == 0 && range.length % 4 == 0, "the range of channels must begin at and be a multiple of 4");
    MPSRequire(_numberOfImages == 1, "there must be one image only");
    MPSRequire(NSMaxRange(range) <= slicesFor(_featureChannels) * 4, "the range is outside the image's channels");
    return [[MPSImage alloc] initWithParentImage:self sliceRange:NSMakeRange(range.location / 4, range.length / 4) featureChannels:range.length];
}

- (id<MTLTexture>)newTexture { return [_device newTextureWithDescriptor:_descriptor]; }
- (id<MTLTexture>)texture
{
    @synchronized(self) {
        if (!_texture)
            _texture = _parent ? [_parent.texture newTextureViewWithPixelFormat:self.pixelFormat textureType:_textureType levels:NSMakeRange(0, 1) slices:_slices] : [self newTexture];
        return _texture;
    }
}
- (MTLPixelFormat)pixelFormat { return formats[_format].format; }
- (MPSImageFeatureChannelFormat)featureChannelFormat { return formats[_format].kind; }
- (NSUInteger)precision { return (const uint8_t[]){0, 8, 16, 11, 24}[formats[_format].kind]; }
- (size_t)pixelSize { return formats[_format].size * slicesFor(_featureChannels); }
- (NSUInteger)resourceSize { return _texture ? _texture.allocatedSize : self.pixelSize * _width * _height * _numberOfImages; }
- (MPSPurgeableState)setPurgeableState:(MPSPurgeableState)state
{
    if (_parent) return [_parent setPurgeableState:state];
    if (!_texture) return MPSPurgeableStateAllocationDeferred;
    return (MPSPurgeableState)[_texture setPurgeableState:(MTLPurgeableState)state];
}
- (void)synchronizeOnCommandBuffer:(id<MTLCommandBuffer>)buffer
{
    id<MTLTexture> t = self.texture;
    if (t.storageMode != MTLStorageModeManaged) return;
    id<MTLBlitCommandEncoder> e = [buffer blitCommandEncoder];
    [e synchronizeResource:t], [e endEncoding];
}

/* --- bytes --- */

/* Between the texture and memory where a pixel's next is `column` bytes on, a row's `row`, a channel's `plane` and an image's `image`. */
- (void)move:(uint8_t *)bytes write:(BOOL)write column:(NSUInteger)column row:(NSUInteger)row plane:(NSUInteger)plane image:(NSUInteger)image region:(MTLRegion)r info:(MPSImageReadWriteParams)p at:(NSUInteger)index
{
    NSUInteger each = formats[_format].components, size = formats[_format].size / each, slices = slicesFor(_featureChannels), images = MAX(r.size.depth, 1u);
    NSUInteger first = p.featureChannelOffset, count = p.numberOfFeatureChannelsToReadWrite;
    MPSRequire(bytes, "dataBytes may not be NULL");
    MPSRequire(first % 4 == 0 && count && first + count <= _featureChannels, "channels %lu to %lu are not among %lu, or don't begin at a multiple of 4", first, first + count, _featureChannels);
    MPSRequire(index + r.origin.z + images <= _numberOfImages, "there is no image %lu", index + r.origin.z + images - 1);
    MPSRequire(r.origin.x + r.size.width <= _width && r.origin.y + r.size.height <= _height, "the region is outside the image");
    id<MTLTexture> t = self.texture;
    NSUInteger pixel = formats[_format].size, line = pixel * r.size.width;
    MTLRegion flat = MTLRegionMake2D(r.origin.x, r.origin.y, r.size.width, r.size.height);
    NSMutableData *between = [NSMutableData dataWithLength:line * r.size.height];
    for (NSUInteger k = 0; k < images; k++)
        for (NSUInteger c = 0; c < count; c += 4) {
            NSUInteger slice = (index + r.origin.z + k) * slices + (first + c) / 4, n = MIN(count - c, each);
            uint8_t *there = between.mutableBytes;
            /* (What has no channel becomes 0.) */
            if (write) memset(there, 0, between.length);
            else [t getBytes:there bytesPerRow:line bytesPerImage:between.length fromRegion:flat mipmapLevel:0 slice:slice];
            for (NSUInteger y = 0; y < r.size.height; y++)
                for (NSUInteger x = 0; x < r.size.width; x++)
                    for (NSUInteger i = 0; i < n; i++) {
                        uint8_t *mine = bytes + k * image + (c + i) * plane + y * row + x * column, *its = there + y * line + x * pixel + i * size;
                        if (write) memcpy(its, mine, size);
                        else memcpy(mine, its, size);
                    }
            if (write) [t replaceRegion:flat mipmapLevel:0 slice:slice withBytes:there bytesPerRow:line bytesPerImage:between.length];
        }
}
- (void)move:(uint8_t *)bytes write:(BOOL)write layout:(MPSDataLayout)layout column:(NSUInteger)column row:(NSUInteger)row image:(NSUInteger)image region:(MTLRegion)r info:(MPSImageReadWriteParams)p at:(NSUInteger)index
{
    NSUInteger size = formats[_format].size / formats[_format].components, count = p.numberOfFeatureChannelsToReadWrite;
    BOOL planes = layout == MPSDataLayoutFeatureChannelsxHeightxWidth;
    [self move:bytes write:write column:column ?: planes ? size : size * count row:row plane:planes ? row * r.size.height : size image:image ?: planes ? row * r.size.height * count : row * r.size.height region:r info:p at:index];
}
- (void)whole:(uint8_t *)bytes write:(BOOL)write layout:(MPSDataLayout)layout at:(NSUInteger)index
{
    NSUInteger size = formats[_format].size / formats[_format].components;
    NSUInteger row = _width * size * (layout == MPSDataLayoutFeatureChannelsxHeightxWidth ? 1 : _featureChannels);
    [self move:bytes write:write layout:layout column:0 row:row image:0 region:MTLRegionMake2D(0, 0, _width, _height) info:(MPSImageReadWriteParams){0, _featureChannels} at:index];
}
- (void)readBytes:(void *)bytes dataLayout:(MPSDataLayout)layout bytesPerRow:(NSUInteger)row region:(MTLRegion)r featureChannelInfo:(MPSImageReadWriteParams)p imageIndex:(NSUInteger)i
{
    [self move:bytes write:NO layout:layout column:0 row:row image:0 region:r info:p at:i];
}
- (void)writeBytes:(const void *)bytes dataLayout:(MPSDataLayout)layout bytesPerRow:(NSUInteger)row region:(MTLRegion)r featureChannelInfo:(MPSImageReadWriteParams)p imageIndex:(NSUInteger)i
{
    [self move:(void *)bytes write:YES layout:layout column:0 row:row image:0 region:r info:p at:i];
}
- (void)writeBytes:(const void *)bytes dataLayout:(MPSDataLayout)layout bytesPerColumn:(NSUInteger)column bytesPerRow:(NSUInteger)row bytesPerImage:(NSUInteger)image region:(MTLRegion)r
    featureChannelInfo:(MPSImageReadWriteParams)p imageIndex:(NSUInteger)i
{
    [self move:(void *)bytes write:YES layout:layout column:column row:row image:image region:r info:p at:i];
}
- (void)readBytes:(void *)bytes dataLayout:(MPSDataLayout)layout bytesPerRow:(NSUInteger)row bytesPerImage:(NSUInteger)image region:(MTLRegion)r featureChannelInfo:(MPSImageReadWriteParams)p
       imageIndex:(NSUInteger)i
{
    [self move:bytes write:NO layout:layout column:0 row:row image:image region:r info:p at:i];
}
- (void)writeBytes:(const void *)bytes dataLayout:(MPSDataLayout)layout bytesPerRow:(NSUInteger)row bytesPerImage:(NSUInteger)image region:(MTLRegion)r featureChannelInfo:(MPSImageReadWriteParams)p
        imageIndex:(NSUInteger)i
{
    [self move:(void *)bytes write:YES layout:layout column:0 row:row image:image region:r info:p at:i];
}
- (void)readBytes:(void *)bytes dataLayout:(MPSDataLayout)layout imageIndex:(NSUInteger)i { [self whole:bytes write:NO layout:layout at:i]; }
- (void)writeBytes:(const void *)bytes dataLayout:(MPSDataLayout)layout imageIndex:(NSUInteger)i { [self whole:(void *)bytes write:YES layout:layout at:i]; }
@end

@implementation MPSTemporaryImage {
    FinchMPSPool *_pool;
}
@synthesize readCount = _readCount;
+ (id<MPSImageAllocator>)defaultAllocator { return allocator(YES); }
+ (instancetype)temporaryImageWithCommandBuffer:(id<MTLCommandBuffer>)buffer imageDescriptor:(const MPSImageDescriptor *)d
{
    return [self temporaryImageWithCommandBuffer:buffer textureDescriptor:((MPSImageDescriptor *)d).texture featureChannels:((MPSImageDescriptor *)d).featureChannels];
}
+ (instancetype)temporaryImageWithCommandBuffer:(id<MTLCommandBuffer>)buffer textureDescriptor:(const MTLTextureDescriptor *)t
{
    int format = find(((MTLTextureDescriptor *)t).pixelFormat);
    return [self temporaryImageWithCommandBuffer:buffer textureDescriptor:t featureChannels:format < 0 ? 1 : formats[format].components];
}
+ (instancetype)temporaryImageWithCommandBuffer:(id<MTLCommandBuffer>)buffer textureDescriptor:(const MTLTextureDescriptor *)t featureChannels:(NSUInteger)channels
{
    MPSRequire(buffer && t, "there must be a command buffer and a descriptor");
    return [[self alloc] initWithPool:[FinchMPSPool poolOf:buffer] texture:[(MTLTextureDescriptor *)t copy] channels:channels device:buffer.device];
}
- (instancetype)initWithPool:(FinchMPSPool *)pool texture:(MTLTextureDescriptor *)t channels:(NSUInteger)channels device:(id<MTLDevice>)device
{
    MPSRequire(t.storageMode == MTLStorageModePrivate, "the storage of a temporary image must be private");
    MPSImageDescriptor *any = [MPSImageDescriptor new];
    if ((self = [super initWithDevice:device imageDescriptor:any])) {
        _descriptor = t, _pool = pool, _readCount = 1;
        [self take:t channels:channels device:device];
    }
    return self;
}
/* (Only a hint.) */
+ (void)prefetchStorageWithCommandBuffer:(id<MTLCommandBuffer>)buffer imageDescriptorList:(NSArray<MPSImageDescriptor *> *)list {}
- (id<MTLTexture>)newTexture { return [_pool textureOf:_descriptor]; }
- (id<MTLTexture>)texture
{
    MPSRequire(_readCount, "the memory of a temporary object is gone once its readCount is 0");
    return [super texture];
}
- (void)setReadCount:(NSUInteger)n
{
    if (n == _readCount) return;
    MPSRequire(_readCount, "readCount may not change once it is 0");
    if (!(_readCount = n)) [_pool giveBack:_texture], _texture = nil;
}
@end

/* --- batches --- */

NSUInteger
MPSImageBatchIncrementReadCount(MPSImageBatch *batch, NSInteger amount)
{
    NSUInteger n = 0;
    for (MPSImage *i in [NSOrderedSet orderedSetWithArray:batch]) {
        if (![i isKindOfClass:MPSTemporaryImage.class]) continue;
        MPSTemporaryImage *t = (MPSTemporaryImage *)i;
        t.readCount = (NSUInteger)((NSInteger)t.readCount + amount), n++;
    }
    return n;
}
void
MPSImageBatchSynchronize(MPSImageBatch *batch, id<MTLCommandBuffer> buffer)
{
    for (MPSImage *i in [NSOrderedSet orderedSetWithArray:batch]) [i synchronizeOnCommandBuffer:buffer];
}
NSUInteger
MPSImageBatchResourceSize(MPSImageBatch *batch)
{
    NSUInteger sum = 0;
    for (MPSImage *i in [NSOrderedSet orderedSetWithArray:batch]) sum += i.resourceSize;
    return sum;
}
NSInteger
MPSImageBatchIterate(MPSImageBatch *batch, NSInteger (^block)(MPSImage *, NSUInteger))
{
    NSInteger answer = NSIntegerMin;
    for (MPSImage *i in [NSOrderedSet orderedSetWithArray:batch])
        if ((answer = block(i, [batch indexOfObjectIdenticalTo:i])) > NSIntegerMin) break;
    return answer;
}

MPSImageType
MPSGetImageType(MPSImage *image)
{
    uint32_t type = image.numberOfImages > 1 ? MPSImageTypeArray2d_array : image.featureChannels > 4 ? MPSImageType2d_array : MPSImageType2d;
    if (image.featureChannels < 3) type |= MPSImageType_noAlpha;
    if (image.featureChannelFormat == MPSImageFeatureChannelFormatUnorm8) type |= MPSImageType_texelFormatUnorm8;
    if (image.featureChannelFormat == MPSImageFeatureChannelFormatFloat16) type |= MPSImageType_texelFormatFloat16;
    return (MPSImageType)type;
}
