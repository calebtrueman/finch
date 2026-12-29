/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* The software Metal device's memory: buffers, textures and their views, heaps, samplers. */
#import "MTLSoft.h"
#import <mach/mach.h>
#import <stdatomic.h>
#import <sys/mman.h>

static _Atomic(NSUInteger) allocated;

@implementation FinchMTLMemory
- (instancetype)initWithLength:(size_t)length
{
    if (!(self = [super init]))
        return nil;
    /* (whole pages, so that what one buffer holds is never in another's page) */
    size_t whole = round_page(length ? length : 1);
    void *p = mmap(NULL, whole, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
    if (p == MAP_FAILED)
        return nil;
    _bytes = p, _length = length, _mapped = _counted = YES;
    atomic_fetch_add(&allocated, whole);
    soft_memory_add(_bytes, whole);
    return self;
}
- (instancetype)initWithBytesNoCopy:(void *)bytes length:(size_t)length deallocator:(void (^)(void *, NSUInteger))deallocator
{
    if (!(self = [super init]))
        return nil;
    _bytes = bytes, _length = length, _deallocator = [deallocator copy];
    soft_memory_add(_bytes, length);
    return self;
}
- (void)dealloc
{
    if (!_bytes)
        return;
    soft_memory_remove(_bytes);
    if (_mapped) {
        munmap(_bytes, round_page(_length ? _length : 1));
        atomic_fetch_sub(&allocated, round_page(_length ? _length : 1));
    } else if (_deallocator)
        _deallocator(_bytes, _length);
}
+ (NSUInteger)currentSize { return atomic_load(&allocated); }
@end

/* --- what resources have in common --- */

@implementation FinchMTLResource
@synthesize label = _label;
- (id<MTLDevice>)device { return FinchMTLDevice.shared; }
- (MTLCPUCacheMode)cpuCacheMode { return (_options & MTLResourceCPUCacheModeMask) >> MTLResourceCPUCacheModeShift; }
- (MTLStorageMode)storageMode { return (_options & MTLResourceStorageModeMask) >> MTLResourceStorageModeShift; }
- (MTLHazardTrackingMode)hazardTrackingMode { return (_options & MTLResourceHazardTrackingModeMask) >> MTLResourceHazardTrackingModeShift; }
- (MTLResourceOptions)resourceOptions { return _options; }
/* The memory is never taken away, so it's never volatile. */
- (MTLPurgeableState)setPurgeableState:(MTLPurgeableState)state { return MTLPurgeableStateNonVolatile; }
- (id<MTLHeap>)heap { return _heap; }
/* (known to the program only where it chose it) */
- (NSUInteger)heapOffset { return _heap.type == MTLHeapTypePlacement ? _heapOffset : 0; }
- (NSUInteger)allocatedSize { return _size; }
- (void)makeAliasable
{
    if (_heap && !_aliasable)
        [_heap releaseRange:_heapOffset];
    _aliasable = _aliasable || _heap;
}
- (BOOL)isAliasable { return _aliasable; }
- (kern_return_t)setOwnerWithIdentity:(task_id_token_t)token { return KERN_NOT_SUPPORTED; }
- (void)dealloc
{
    if (_heap && !_aliasable)
        [_heap releaseRange:_heapOffset];
}
@end

/* Tracked unless said otherwise; in a heap, as the heap. */
static MTLResourceOptions
tracked(MTLResourceOptions options, MTLHazardTrackingMode otherwise)
{
    options &= MTLResourceCPUCacheModeMask | MTLResourceStorageModeMask | MTLResourceHazardTrackingModeMask;
    if (!(options & MTLResourceHazardTrackingModeMask))
        options |= otherwise << MTLResourceHazardTrackingModeShift;
    return options;
}

/* --- buffers --- */

@implementation FinchMTLBuffer
- (NSUInteger)length { return _size; }
- (void *)contents { return _base; }
- (void)didModifyRange:(NSRange)range {}
- (id<MTLTexture>)newTextureWithDescriptor:(MTLTextureDescriptor *)d offset:(NSUInteger)offset bytesPerRow:(NSUInteger)bytesPerRow
{
    const SoftFormat *format = soft_format((unsigned)d.pixelFormat);
    BOOL texels = d.textureType == MTLTextureTypeTextureBuffer;
    if (!format || format->decode || (!texels && d.textureType != MTLTextureType2D) || d.mipmapLevelCount > 1 || offset % 16 ||
        bytesPerRow < d.width * format->bytes || offset + bytesPerRow * (texels ? 1 : d.height) > _size)
        return nil;
    FinchMTLTexture *t = [[FinchMTLTexture alloc] init];
    t->_memory = _memory;
    t->_options = _options;
    t->_t = (SoftTexture){.format = format, .type = (uint8_t)d.textureType, .samples = 1, .levels = 1, .slices = 1};
    soft_texture_layout(&t->_t, (uint32_t)d.width, texels ? 1 : (uint32_t)d.height, 1);
    t->_t.level[0].row_bytes = bytesPerRow;
    t->_t.level[0].image_bytes = t->_t.slice_bytes = bytesPerRow * (texels ? 1 : d.height);
    t->_base = _base + offset;
    [t finishWithDescriptor:d];
    [t setBuffer:self offset:offset bytesPerRow:bytesPerRow];
    return t;
}
- (void)addDebugMarker:(NSString *)marker range:(NSRange)range {}
- (void)removeAllDebugMarkers {}
- (id<MTLBuffer>)remoteStorageBuffer { return nil; }
- (id<MTLBuffer>)newRemoteBufferViewForDevice:(id<MTLDevice>)device { return nil; }
- (MTLGPUAddress)gpuAddress { return (MTLGPUAddress)_base; }
- (MTLBufferSparseTier)sparseBufferTier { return MTLBufferSparseTierNone; }
- (NSString *)description
{
    return [NSString stringWithFormat:@"<%@: %p>\n    label = %@ \n    length = %lu", self.class, self, self.label ?: @"<none>",
                                      (unsigned long)_size];
}
@end

FinchMTLBuffer *
FinchMTLBufferNew(FinchMTLMemory *memory, NSUInteger length, MTLResourceOptions options)
{
    if (!memory)
        return nil;
    FinchMTLBuffer *b = [[FinchMTLBuffer alloc] init];
    b->_memory = memory, b->_base = memory->_bytes, b->_size = length;
    b->_options = tracked(options, MTLHazardTrackingModeTracked);
    return b;
}

/* --- textures --- */

@implementation FinchMTLTexture {
    MTLTextureUsage _usage;
    FinchMTLTexture *_parent;
    NSUInteger _parentLevel, _parentSlice, _bufferOffset, _bufferBytesPerRow, _plane;
    id<MTLBuffer> _buffer;
    IOSurfaceRef _surface;
    BOOL _framebufferOnly, _drawable;
    BOOL _optimized;
}
- (void)dealloc
{
    soft_handle_free(_handle);
    if (_surface) {
        if (_drawable)
            IOSurfaceDecrementUseCount(_surface);
        CFRelease(_surface);
    }
}

/* The layout set: the rest of what a descriptor says, and the texture can be used. */
- (void)finishWithDescriptor:(MTLTextureDescriptor *)d
{
    _t.base = _base;
    _usage = d.usage;
    _optimized = d.allowGPUOptimizedContents;
    [self setSwizzle:d.swizzle];
    _handle = soft_handle_new(SOFT_HANDLE_TEXTURE, &_t);
}
- (void)setSwizzle:(MTLTextureSwizzleChannels)s
{
    _t.swizzle[0] = s.red, _t.swizzle[1] = s.green, _t.swizzle[2] = s.blue, _t.swizzle[3] = s.alpha;
    _t.swizzled = s.red != MTLTextureSwizzleRed || s.green != MTLTextureSwizzleGreen || s.blue != MTLTextureSwizzleBlue ||
                  s.alpha != MTLTextureSwizzleAlpha;
}
- (void)setBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset bytesPerRow:(NSUInteger)bytesPerRow
{
    _buffer = buffer, _bufferOffset = offset, _bufferBytesPerRow = bytesPerRow;
    _size = _t.slice_bytes;
}
- (void)setSurface:(IOSurfaceRef)surface plane:(NSUInteger)plane
{
    /* (as on macOS that isn't a use of the surface: only work that runs is, and a drawable) */
    _surface = (IOSurfaceRef)CFRetain(surface), _plane = plane;
}

static BOOL
is_cube(NSUInteger type)
{
    return type == MTLTextureTypeCube || type == MTLTextureTypeCubeArray;
}
static BOOL
is_multisample(NSUInteger type)
{
    return type == MTLTextureType2DMultisample || type == MTLTextureType2DMultisampleArray;
}

/* The layout of what a descriptor describes; 0 bytes for what the device can't have. */
uint64_t
FinchMTLTextureLayout(MTLTextureDescriptor *d, SoftTexture *t)
{
    memset(t, 0, sizeof *t);
    NSUInteger type = d.textureType, width = d.width, height = d.height, depth = d.depth, layers = d.arrayLength, levels = d.mipmapLevelCount;
    BOOL one = type == MTLTextureType1D || type == MTLTextureType1DArray || type == MTLTextureTypeTextureBuffer;
    if (!(t->format = soft_format((unsigned)d.pixelFormat)) || !width || !height || !depth || !layers || !levels)
        return 0;
    if (type > MTLTextureTypeTextureBuffer || width > (type == MTLTextureTypeTextureBuffer ? 1u << 28 : type == MTLTextureType3D ? 2048 : 16384) ||
        height > (one ? 1 : type == MTLTextureType3D ? 2048 : 16384) || depth > (type == MTLTextureType3D ? 2048 : 1) || layers > 2048 ||
        (is_cube(type) && width != height))
        return 0;
    /* (compressed ones are flat, or cubes; ETC2's and EAC's have no depth) */
    if (t->format->decode && (one || is_multisample(type) || (type == MTLTextureType3D && d.pixelFormat >= 170 && d.pixelFormat <= 183)))
        return 0;
    BOOL array = type == MTLTextureType1DArray || type == MTLTextureType2DArray || type == MTLTextureTypeCubeArray ||
                 type == MTLTextureType2DMultisampleArray;
    if ((!array && layers > 1) || (is_multisample(type) ? levels > 1 || (d.sampleCount != 2 && d.sampleCount != 4) : d.sampleCount > 1))
        return 0;
    NSUInteger full = 1;
    while (MAX(MAX(width, height), depth) >> full)
        full++;
    if (levels > full || ((type == MTLTextureType1D || type == MTLTextureType1DArray || type == MTLTextureTypeTextureBuffer) && levels > 1))
        return 0;
    t->type = (uint8_t)type;
    t->samples = is_multisample(type) ? (uint8_t)d.sampleCount : 1;
    t->levels = (uint32_t)levels;
    t->slices = (uint32_t)(layers * (is_cube(type) ? 6 : 1));
    return soft_texture_layout(t, (uint32_t)width, (uint32_t)height, (uint32_t)depth);
}

FinchMTLTexture *
FinchMTLTextureNew(MTLTextureDescriptor *d, FinchMTLMemory *memory, uint8_t *base)
{
    SoftTexture t;
    uint64_t size = FinchMTLTextureLayout(d, &t);
    if (!size)
        return nil;
    if (!memory && !(memory = [[FinchMTLMemory alloc] initWithLength:size]))
        return nil;
    FinchMTLTexture *x = [[FinchMTLTexture alloc] init];
    x->_memory = memory, x->_base = base ?: memory->_bytes, x->_size = size, x->_t = t;
    x->_options = tracked(d.resourceOptions, MTLHazardTrackingModeTracked);
    [x finishWithDescriptor:d];
    return x;
}

FinchMTLTexture *
FinchMTLTextureOnSurface(MTLTextureDescriptor *d, IOSurfaceRef surface, NSUInteger plane)
{
    SoftTexture t;
    BOOL planar = surface && IOSurfaceGetPlaneCount(surface) > 0;
    if (!surface || (planar ? plane >= IOSurfaceGetPlaneCount(surface) : plane > 0) || d.textureType != MTLTextureType2D ||
        d.mipmapLevelCount > 1 || !FinchMTLTextureLayout(d, &t))
        return nil;
    size_t row = planar ? IOSurfaceGetBytesPerRowOfPlane(surface, plane) : IOSurfaceGetBytesPerRow(surface);
    size_t height = planar ? IOSurfaceGetHeightOfPlane(surface, plane) : IOSurfaceGetHeight(surface);
    uint8_t *base = planar ? IOSurfaceGetBaseAddressOfPlane(surface, plane) : IOSurfaceGetBaseAddress(surface);
    if (!base || t.format->decode || d.width * t.format->bytes > row || d.height > height)
        return nil;
    FinchMTLTexture *x = [[FinchMTLTexture alloc] init];
    t.level[0].row_bytes = row;
    t.level[0].image_bytes = t.slice_bytes = row * d.height;
    x->_base = base, x->_size = row * height, x->_t = t;
    x->_options = tracked(d.resourceOptions, MTLHazardTrackingModeTracked);
    [x setSurface:surface plane:plane];
    [x finishWithDescriptor:d];
    return x;
}

- (id<MTLResource>)rootResource { return _parent ? (_parent.rootResource ?: _parent) : _buffer; }
- (id<MTLTexture>)parentTexture { return _parent; }
- (NSUInteger)parentRelativeLevel { return _parentLevel; }
- (NSUInteger)parentRelativeSlice { return _parentSlice; }
- (id<MTLBuffer>)buffer { return _buffer; }
- (NSUInteger)bufferOffset { return _bufferOffset; }
- (NSUInteger)bufferBytesPerRow { return _bufferBytesPerRow; }
- (IOSurfaceRef)iosurface { return _surface; }
- (NSUInteger)iosurfacePlane { return _plane; }
- (MTLTextureType)textureType { return _t.type; }
- (MTLPixelFormat)pixelFormat { return _t.format->format; }
- (NSUInteger)width { return _t.level[0].width; }
- (NSUInteger)height { return _t.level[0].height; }
- (NSUInteger)depth { return _t.level[0].depth; }
- (NSUInteger)mipmapLevelCount { return _t.levels; }
- (NSUInteger)sampleCount { return _t.samples; }
- (NSUInteger)arrayLength { return _t.slices / (is_cube(_t.type) ? 6 : 1); }
- (MTLTextureUsage)usage { return _usage; }
- (BOOL)isShareable { return NO; }
- (BOOL)isFramebufferOnly { return _framebufferOnly; }
/* CAMetalLayer's drawables: the layer gives the surface to no other while this texture is there. */
- (void)_finchIsDrawable:(BOOL)framebufferOnly
{
    _framebufferOnly = framebufferOnly;
    if (_surface && !_drawable)
        _drawable = YES, IOSurfaceIncrementUseCount(_surface);
}
- (BOOL)isSparse { return NO; }
- (BOOL)allowGPUOptimizedContents { return _optimized; }
- (MTLTextureCompressionType)compressionType { return MTLTextureCompressionTypeLossless; }
- (MTLResourceID)gpuResourceID { return (MTLResourceID){_handle}; }
- (MTLTextureSparseTier)sparseTextureTier { return MTLTextureSparseTierNone; }
- (id<MTLTexture>)remoteStorageTexture { return nil; }
- (id<MTLTexture>)newRemoteTextureViewForDevice:(id<MTLDevice>)device { return nil; }
- (MTLSharedTextureHandle *)newSharedTextureHandle { return nil; }
- (MTLTextureSwizzleChannels)swizzle
{
    return MTLTextureSwizzleChannelsMake(_t.swizzle[0], _t.swizzle[1], _t.swizzle[2], _t.swizzle[3]);
}

/* A region of a compressed level in blocks: those it touches. Others stay as they are. */
void
FinchMTLBlocks(const SoftFormat *f, MTLOrigin *o, NSUInteger *width, NSUInteger *height)
{
    if (!f->decode)
        return;
    NSUInteger x = o->x / f->block_width, y = o->y / f->block_height;
    *width = soft_columns(f, (uint32_t)(o->x + *width)) - x, *height = soft_rows(f, (uint32_t)(o->y + *height)) - y;
    o->x = x, o->y = y;
}

/* Between memory and a region of a level; what lies outside of the level isn't touched. */
- (void)move:(uint8_t *)bytes row:(NSUInteger)row image:(NSUInteger)image region:(MTLRegion)r level:(NSUInteger)level slice:(NSUInteger)slice
          in:(BOOL)in
{
    if (level >= _t.levels || slice >= _t.slices || !bytes)
        return;
    const SoftLevel *l = &_t.level[level];
    if (r.origin.x >= l->width || r.origin.y >= l->height || r.origin.z >= l->depth)
        return;
    size_t texel = (size_t)_t.format->bytes * _t.samples;
    NSUInteger w = MIN(r.size.width, l->width - r.origin.x), h = MIN(r.size.height, l->height - r.origin.y),
               d = MIN(r.size.depth, l->depth - r.origin.z);
    FinchMTLBlocks(_t.format, &r.origin, &w, &h);
    for (NSUInteger z = 0; z < d; z++)
        for (NSUInteger y = 0; y < h; y++) {
            uint8_t *mine = soft_texel(&_t, (uint32_t)level, (uint32_t)slice, (uint32_t)r.origin.x, (uint32_t)(r.origin.y + y),
                                       (uint32_t)(r.origin.z + z), 0);
            uint8_t *theirs = bytes + z * image + y * row;
            if (in)
                memcpy(mine, theirs, w * texel);
            else
                memcpy(theirs, mine, w * texel);
        }
}
- (void)getBytes:(void *)bytes bytesPerRow:(NSUInteger)row bytesPerImage:(NSUInteger)image fromRegion:(MTLRegion)region
     mipmapLevel:(NSUInteger)level slice:(NSUInteger)slice
{
    [self move:bytes row:row image:image region:region level:level slice:slice in:NO];
}
- (void)replaceRegion:(MTLRegion)region mipmapLevel:(NSUInteger)level slice:(NSUInteger)slice withBytes:(const void *)bytes
          bytesPerRow:(NSUInteger)row bytesPerImage:(NSUInteger)image
{
    [self move:(uint8_t *)bytes row:row image:image region:region level:level slice:slice in:YES];
}
- (void)getBytes:(void *)bytes bytesPerRow:(NSUInteger)row fromRegion:(MTLRegion)region mipmapLevel:(NSUInteger)level
{
    [self move:bytes row:row image:0 region:region level:level slice:0 in:NO];
}
- (void)replaceRegion:(MTLRegion)region mipmapLevel:(NSUInteger)level withBytes:(const void *)bytes bytesPerRow:(NSUInteger)row
{
    [self move:(uint8_t *)bytes row:row image:0 region:region level:level slice:0 in:YES];
}

/* --- views --- */

/* Formats a texture's contents can be read as: the same size, colour with colour. */
static const SoftFormat *
view_format(const SoftFormat *from, MTLPixelFormat to)
{
    const SoftFormat *f = soft_format((unsigned)to);
    if (!f || f == from)
        return f;
    if (from->decode || f->decode)               /* (the same blocks, sRGB or not) */
        return from->decode == f->decode || (from->format >= 186 ? ABS(from->format - f->format) == 18 : (from->format ^ 1) == f->format && from->srgb != f->srgb) ? f : NULL;
    BOOL color = from->kind <= SOFT_KIND_SINT && f->kind <= SOFT_KIND_SINT;
    BOOL stencil = from->kind == SOFT_KIND_DEPTH_STENCIL && f->format == MTLPixelFormatX32_Stencil8;
    return (color && f->bytes == from->bytes) || stencil ? f : NULL;
}
- (id<MTLTexture>)newTextureViewWithPixelFormat:(MTLPixelFormat)format textureType:(MTLTextureType)type levels:(NSRange)levels
                                         slices:(NSRange)slices swizzle:(MTLTextureSwizzleChannels)swizzle
{
    const SoftFormat *f = view_format(_t.format, format);
    if (!f || !levels.length || !slices.length || NSMaxRange(levels) > _t.levels || NSMaxRange(slices) > _t.slices)
        return nil;
    BOOL three = _t.type == MTLTextureType3D, one = _t.type == MTLTextureType1D || _t.type == MTLTextureType1DArray;
    if (type != _t.type &&
        (three || type == MTLTextureType3D || is_multisample(type) != is_multisample(_t.type) || type == MTLTextureTypeTextureBuffer ||
         _t.type == MTLTextureTypeTextureBuffer || (type == MTLTextureType1D || type == MTLTextureType1DArray) != one))
        return nil;
    if (is_cube(type) ? slices.length % 6 || (type == MTLTextureTypeCube && slices.length != 6) || _t.level[0].width != _t.level[0].height
                      : (type == MTLTextureType1D || type == MTLTextureType2D || type == MTLTextureType2DMultisample) && slices.length > 1)
        return nil;
    FinchMTLTexture *v = [[FinchMTLTexture alloc] init];
    v->_memory = _memory, v->_options = _options, v->_size = _size;
    v->_t = _t;
    v->_t.format = f, v->_t.type = (uint8_t)type;
    v->_t.levels = (uint32_t)levels.length, v->_t.slices = (uint32_t)slices.length;
    memmove(v->_t.level, _t.level + levels.location, levels.length * sizeof(SoftLevel));
    v->_t.base = v->_base = _base + slices.location * _t.slice_bytes;
    /* (a view's channels are chosen from what the texture's own choice gives) */
    uint8_t mine[6] = {MTLTextureSwizzleZero, MTLTextureSwizzleOne, _t.swizzle[0], _t.swizzle[1], _t.swizzle[2], _t.swizzle[3]};
    [v setSwizzle:MTLTextureSwizzleChannelsMake(mine[swizzle.red], mine[swizzle.green], mine[swizzle.blue], mine[swizzle.alpha])];
    v->_usage = _usage, v->_optimized = _optimized;
    v->_parent = self, v->_parentLevel = levels.location, v->_parentSlice = slices.location;
    v->_buffer = _buffer, v->_bufferOffset = _bufferOffset, v->_bufferBytesPerRow = _bufferBytesPerRow;
    if (_surface)
        [v setSurface:_surface plane:_plane];
    v->_handle = soft_handle_new(SOFT_HANDLE_TEXTURE, &v->_t);
    return v;
}
- (id<MTLTexture>)newTextureViewWithPixelFormat:(MTLPixelFormat)format textureType:(MTLTextureType)type levels:(NSRange)levels slices:(NSRange)slices
{
    return [self newTextureViewWithPixelFormat:format textureType:type levels:levels slices:slices
                                       swizzle:MTLTextureSwizzleChannelsMake(MTLTextureSwizzleRed, MTLTextureSwizzleGreen, MTLTextureSwizzleBlue,
                                                                             MTLTextureSwizzleAlpha)];
}
- (id<MTLTexture>)newTextureViewWithPixelFormat:(MTLPixelFormat)format
{
    return [self newTextureViewWithPixelFormat:format textureType:_t.type levels:NSMakeRange(0, _t.levels) slices:NSMakeRange(0, _t.slices)];
}
- (id<MTLTexture>)newTextureViewWithDescriptor:(MTLTextureViewDescriptor *)d
{
    return [self newTextureViewWithPixelFormat:d.pixelFormat textureType:d.textureType levels:d.levelRange slices:d.sliceRange swizzle:d.swizzle];
}
- (NSString *)description
{
    return [NSString stringWithFormat:@"<%@: %p>\n    label = %@ \n    textureType = %lu \n    pixelFormat = %s \n    width = %lu \n    height = %lu",
                                      self.class, self, self.label ?: @"<none>", (unsigned long)_t.type,
                                      MTLPixelFormatGetName(_t.format->format), (unsigned long)self.width, (unsigned long)self.height];
}
@end

/* --- heaps --- */

@implementation FinchMTLHeap {
    FinchMTLMemory *_memory;
    MTLHeapDescriptor *_d;
    MTLResourceOptions _options;
    NSMutableDictionary<NSNumber *, NSNumber *> *_used;  /* lengths, by offset */
    os_unfair_lock _lock;
}
@synthesize label = _label;
- (instancetype)initWithDescriptor:(MTLHeapDescriptor *)d
{
    if (!(self = [super init]))
        return nil;
    _d = [d copy];
    _memory = d.size ? [[FinchMTLMemory alloc] initWithLength:round_page(d.size)] : nil;
    if (!_memory)
        return nil;
    _options = tracked(d.resourceOptions, MTLHazardTrackingModeUntracked);
    _used = [NSMutableDictionary dictionary];
    return self;
}
- (id<MTLDevice>)device { return FinchMTLDevice.shared; }
- (MTLStorageMode)storageMode { return _d.storageMode; }
- (MTLCPUCacheMode)cpuCacheMode { return _d.cpuCacheMode; }
- (MTLHazardTrackingMode)hazardTrackingMode { return (_options & MTLResourceHazardTrackingModeMask) >> MTLResourceHazardTrackingModeShift; }
- (MTLResourceOptions)resourceOptions { return _options; }
- (MTLHeapType)type { return _d.type; }
- (NSUInteger)size { return _memory->_length; }
- (NSUInteger)currentAllocatedSize { return _memory->_length; }
- (NSUInteger)allocatedSize { return _memory->_length; }
- (MTLPurgeableState)setPurgeableState:(MTLPurgeableState)state { return MTLPurgeableStateNonVolatile; }
- (NSUInteger)usedSize
{
    os_unfair_lock_lock(&_lock);
    NSUInteger sum = 0;
    for (NSNumber *n in _used.allValues)
        sum += n.unsignedIntegerValue;
    os_unfair_lock_unlock(&_lock);
    return sum;
}
/* The gaps between what's used, in order (with the lock held). */
- (void)gaps:(void (^)(NSUInteger start, NSUInteger end, BOOL *stop))block
{
    NSUInteger at = 0;
    BOOL stop = NO;
    for (NSNumber *offset in [_used.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        if (offset.unsignedIntegerValue > at)
            block(at, offset.unsignedIntegerValue, &stop);
        if (stop)
            return;
        at = MAX(at, offset.unsignedIntegerValue + _used[offset].unsignedIntegerValue);
    }
    if (at < _memory->_length)
        block(at, _memory->_length, &stop);
}
- (NSUInteger)maxAvailableSizeWithAlignment:(NSUInteger)alignment
{
    __block NSUInteger most = 0;
    alignment = MAX(alignment, 1u);
    os_unfair_lock_lock(&_lock);
    [self gaps:^(NSUInteger start, NSUInteger end, BOOL *stop) {
      start = (start + alignment - 1) / alignment * alignment;
      if (end > start)
          most = MAX(most, end - start);
    }];
    os_unfair_lock_unlock(&_lock);
    return most;
}
- (NSUInteger)take:(NSUInteger)size alignment:(NSUInteger)alignment
{
    __block NSUInteger found = NSNotFound;
    os_unfair_lock_lock(&_lock);
    [self gaps:^(NSUInteger start, NSUInteger end, BOOL *stop) {
      start = (start + alignment - 1) / alignment * alignment;
      if (start + size <= end) {
          found = start;
          *stop = YES;
      }
    }];
    if (found != NSNotFound)
        _used[@(found)] = @(size);
    os_unfair_lock_unlock(&_lock);
    return found;
}
- (void)releaseRange:(NSUInteger)offset
{
    os_unfair_lock_lock(&_lock);
    [_used removeObjectForKey:@(offset)];
    os_unfair_lock_unlock(&_lock);
}

/* What's in a heap has the heap's modes. In one of the placement type, the program says where
   and may put things over one another (nothing is given back). */
- (id)place:(FinchMTLResource *)r at:(NSUInteger)offset
{
    r->_options = _options;
    r->_heap = self, r->_heapOffset = offset, r->_aliasable = _d.type == MTLHeapTypePlacement;
    return r;
}
- (BOOL)matches:(MTLResourceOptions)options
{
    return (options & MTLResourceStorageModeMask) >> MTLResourceStorageModeShift == _d.storageMode;
}
- (id<MTLBuffer>)newBufferAt:(NSUInteger)offset length:(NSUInteger)length
{
    FinchMTLBuffer *b = [[FinchMTLBuffer alloc] init];
    b->_memory = _memory, b->_base = _memory->_bytes + offset, b->_size = length;
    return [self place:b at:offset];
}
- (id<MTLBuffer>)newBufferWithLength:(NSUInteger)length options:(MTLResourceOptions)options
{
    if (!length || _d.type != MTLHeapTypeAutomatic || ![self matches:options])
        return nil;
    NSUInteger offset = [self take:length alignment:256];
    return offset == NSNotFound ? nil : [self newBufferAt:offset length:length];
}
- (id<MTLBuffer>)newBufferWithLength:(NSUInteger)length options:(MTLResourceOptions)options offset:(NSUInteger)offset
{
    if (!length || _d.type != MTLHeapTypePlacement || ![self matches:options] || offset % 256 || offset + length > _memory->_length)
        return nil;
    return [self newBufferAt:offset length:length];
}
- (id<MTLTexture>)newTextureWithDescriptor:(MTLTextureDescriptor *)d
{
    SoftTexture t;
    uint64_t size = FinchMTLTextureLayout(d, &t);
    if (!size || _d.type != MTLHeapTypeAutomatic || d.storageMode != _d.storageMode)
        return nil;
    NSUInteger offset = [self take:size alignment:128];
    return offset == NSNotFound ? nil : [self place:FinchMTLTextureNew(d, _memory, _memory->_bytes + offset) at:offset];
}
- (id<MTLTexture>)newTextureWithDescriptor:(MTLTextureDescriptor *)d offset:(NSUInteger)offset
{
    SoftTexture t;
    uint64_t size = FinchMTLTextureLayout(d, &t);
    if (!size || _d.type != MTLHeapTypePlacement || d.storageMode != _d.storageMode || offset % 128 || offset + size > _memory->_length)
        return nil;
    return [self place:FinchMTLTextureNew(d, _memory, _memory->_bytes + offset) at:offset];
}
- (id<MTLAccelerationStructure>)newAccelerationStructureWithSize:(NSUInteger)size { return nil; }
- (id<MTLAccelerationStructure>)newAccelerationStructureWithDescriptor:(MTLAccelerationStructureDescriptor *)descriptor { return nil; }
- (id<MTLAccelerationStructure>)newAccelerationStructureWithSize:(NSUInteger)size offset:(NSUInteger)offset { return nil; }
- (id<MTLAccelerationStructure>)newAccelerationStructureWithDescriptor:(MTLAccelerationStructureDescriptor *)descriptor offset:(NSUInteger)offset
{
    return nil;
}
@end

/* --- samplers, depth and stencil --- */

@implementation FinchMTLSamplerState {
    NSString *_label;
    NSMutableDictionary *_clamped;
}
- (instancetype)initWithDescriptor:(MTLSamplerDescriptor *)d
{
    if (!(self = [super init]))
        return nil;
    _label = [d.label copy];
    _s = (SoftSampler){.min = d.minFilter, .mag = d.magFilter, .mip = d.mipFilter, .s = d.sAddressMode, .t = d.tAddressMode, .r = d.rAddressMode,
                       .border = d.borderColor, .compare = d.compareFunction, .reduction = d.reductionMode,
                       .anisotropy = (uint8_t)MIN(MAX(d.maxAnisotropy, 1u), 16u), .normalized = d.normalizedCoordinates,
                       .compares = d.compareFunction != MTLCompareFunctionNever, .lod_min = d.lodMinClamp, .lod_max = d.lodMaxClamp,
                       .lod_bias = d.lodBias};
    _handle = soft_handle_new(SOFT_HANDLE_SAMPLER, &_s);
    return self;
}
- (void)dealloc { soft_handle_free(_handle); }
- (NSString *)label { return _label; }
- (id<MTLDevice>)device { return FinchMTLDevice.shared; }
- (MTLResourceID)gpuResourceID { return (MTLResourceID){_handle}; }
/* This sampler with other limits on the level, as an encoder can set it. */
- (FinchMTLSamplerState *)withMinClamp:(float)low maxClamp:(float)high
{
    NSArray *key = @[ @(low), @(high) ];
    @synchronized(self) {
        FinchMTLSamplerState *s = _clamped[key];
        if (!s) {
            s = [[FinchMTLSamplerState alloc] init];
            s->_s = _s;
            s->_s.lod_min = low, s->_s.lod_max = high;
            s->_handle = soft_handle_new(SOFT_HANDLE_SAMPLER, &s->_s);
            _clamped = _clamped ?: [NSMutableDictionary dictionary];
            _clamped[key] = s;
        }
        return s;
    }
}
@end

@implementation FinchMTLDepthStencilState {
    uint64_t _handle;
}
- (instancetype)initWithDescriptor:(MTLDepthStencilDescriptor *)d
{
    if ((self = [super init])) {
        _descriptor = [d copy];
        _handle = soft_handle_new(SOFT_HANDLE_DEPTH_STENCIL, (__bridge const void *)self);
    }
    return self;
}
- (void)dealloc { soft_handle_free(_handle); }
- (MTLResourceID)gpuResourceID { return (MTLResourceID){_handle}; }
- (NSString *)label { return _descriptor.label; }
- (id<MTLDevice>)device { return FinchMTLDevice.shared; }
@end
