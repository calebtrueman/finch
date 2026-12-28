// SPDX-License-Identifier: MIT OR Apache-2.0
// Arrays of up to 16 dimensions in a buffer, and views of them: an order of the dimensions and a slice of each, without a copy.
#import "MPSFinch.h"
#import "MPSKernels.h"
#include <mach-o/getsect.h>
#include <mach-o/ldsyms.h>

enum { Most = 16 };

/* A shape as macOS has it: lengths and slices belong to the dimensions in memory, and the order says which of those is where. */
typedef struct {
    NSUInteger dimensions, lengths[Most];
    MPSDimensionSlice slices[Most];
    unsigned char order[Most];
} Shape;

static Shape
shapeOf(NSUInteger n, const NSUInteger *lengths)
{
    Shape s = {.dimensions = n};
    MPSRequire(n <= Most, "there may be no more than 16 dimensions, not %lu", n);
    unsigned __int128 all = 1;
    for (NSUInteger i = 0; i < Most; i++) {
        s.lengths[i] = i < n ? lengths[i] : 1, s.slices[i] = (MPSDimensionSlice){0, s.lengths[i]}, s.order[i] = (unsigned char)i;
        MPSRequire(s.lengths[i], "the length of dimension %lu is 0", i);
        all *= s.lengths[i];
        MPSRequire(all < 1u << 31, "the product of the lengths must be less than 2^31");
    }
    return s;
}
static NSUInteger countOf(const Shape *s, NSUInteger i) { return s->slices[s->order[i]].length; }
static NSUInteger
numbersOf(const Shape *s)
{
    NSUInteger n = 1;
    for (int i = 0; i < Most; i++) n *= s->slices[i].length;
    return n;
}
static Shape
shapeFrom(NSArray<NSNumber *> *slowestFirst)
{
    NSUInteger n = slowestFirst.count, lengths[Most];
    MPSRequire(n <= Most, "there may be no more than 16 dimensions, not %lu", n);
    for (NSUInteger i = 0; i < n; i++) lengths[i] = slowestFirst[n - 1 - i].unsignedIntegerValue;
    return shapeOf(n, lengths);
}
static size_t bytesOf(MPSDataType t) { return MPSSizeofMPSDataType(t); }

@implementation MPSNDArrayDescriptor {
@public
    Shape _shape;
}
@synthesize dataType = _dataType, preferPackedRows = _preferPackedRows;
+ (instancetype)of:(Shape)shape type:(MPSDataType)type
{
    MPSNDArrayDescriptor *d = [super new];
    d->_shape = shape, d->_dataType = type;
    return d;
}
+ (instancetype)descriptorWithDataType:(MPSDataType)type dimensionCount:(NSUInteger)n dimensionSizes:(NSUInteger *)lengths { return [self of:shapeOf(n, lengths) type:type]; }
+ (instancetype)descriptorWithDataType:(MPSDataType)type shape:(NSArray<NSNumber *> *)shape { return [self of:shapeFrom(shape) type:type]; }
+ (instancetype)descriptorWithDataType:(MPSDataType)type dimensionSizes:(NSUInteger)first, ...
{
    NSUInteger n = 0, lengths[Most];
    va_list all;
    va_start(all, first);
    for (NSUInteger next = first; next; next = va_arg(all, NSUInteger)) {
        MPSRequire(n < Most, "there may be no more than 16 dimensions");
        lengths[n++] = next;
    }
    va_end(all);
    return [self of:shapeOf(n, lengths) type:type];
}
- (NSUInteger)numberOfDimensions { return _shape.dimensions; }
- (void)setNumberOfDimensions:(NSUInteger)n
{
    MPSRequire(n <= Most, "there may be no more than 16 dimensions, not %lu", n);
    _shape.dimensions = n;
}
- (NSUInteger)lengthOfDimension:(NSUInteger)i { return i < _shape.dimensions ? _shape.lengths[_shape.order[i]] : 1; }
- (MPSDimensionSlice)sliceRangeForDimension:(NSUInteger)i { return i < _shape.dimensions ? _shape.slices[_shape.order[i]] : (MPSDimensionSlice){0, 1}; }
- (void)sliceDimension:(NSUInteger)i withSubrange:(MPSDimensionSlice)range
{
    MPSRequire(i < _shape.dimensions, "dimension %lu is not one of %lu", i, _shape.dimensions);
    NSUInteger length = _shape.lengths[_shape.order[i]];
    MPSRequire(range.length && range.start < length && range.length <= length - range.start, "the slice %lu+%lu is not within a length of %lu", range.start, range.length, length);
    _shape.slices[_shape.order[i]] = range;
}
- (void)transposeDimension:(NSUInteger)a withDimension:(NSUInteger)b
{
    MPSRequire(a < _shape.dimensions && b < _shape.dimensions, "dimensions %lu and %lu are not both of %lu", a, b, _shape.dimensions);
    unsigned char was = _shape.order[a];
    _shape.order[a] = _shape.order[b], _shape.order[b] = was;
}
- (void)permuteWithDimensionOrder:(NSUInteger *)to
{
    Shape was = _shape;
    unsigned seen = 0;
    for (NSUInteger i = 0; i < was.dimensions; i++) {
        MPSRequire(to[i] < was.dimensions && !(seen & 1u << to[i]), "the order must have each dimension once");
        seen |= 1u << to[i], _shape.order[to[i]] = was.order[i];
    }
}
- (vector_uchar16)dimensionOrder
{
    vector_uchar16 v;
    for (int i = 0; i < Most; i++) v[i] = _shape.order[i];
    return v;
}
- (NSArray<NSNumber *> *)getShape
{
    NSMutableArray *a = [NSMutableArray new];
    for (NSUInteger i = _shape.dimensions; i--;) [a addObject:@(countOf(&_shape, i))];
    return a;
}
- (void)reshapeWithDimensionCount:(NSUInteger)n dimensionSizes:(NSUInteger *)lengths { [self reshape:shapeOf(n, lengths)]; }
- (void)reshapeWithShape:(NSArray<NSNumber *> *)shape { [self reshape:shapeFrom(shape)]; }
- (void)reshape:(Shape)to
{
    MPSRequire(numbersOf(&to) == numbersOf(&_shape), "%lu numbers can't be reshaped to %lu", numbersOf(&_shape), numbersOf(&to));
    _shape = to;
}
@end

@interface FinchMPSNDArrayAllocator : NSObject <MPSNDArrayAllocator>
@property BOOL temporary;
@end
@implementation FinchMPSNDArrayAllocator
+ (BOOL)supportsSecureCoding { return YES; }
- (instancetype)initWithCoder:(NSCoder *)coder
{
    if ((self = [super init])) _temporary = [coder decodeBoolForKey:@"temporary"];
    return self;
}
- (void)encodeWithCoder:(NSCoder *)coder { [coder encodeBool:_temporary forKey:@"temporary"]; }
- (instancetype)copyWithZone:(NSZone *)zone { return self; }
- (MPSNDArray *)arrayForCommandBuffer:(id<MTLCommandBuffer>)buffer arrayDescriptor:(MPSNDArrayDescriptor *)d kernel:(MPSKernel *)kernel
{
    return _temporary ? [MPSTemporaryNDArray temporaryNDArrayWithCommandBuffer:buffer descriptor:d] : [[MPSNDArray alloc] initWithDevice:buffer.device descriptor:d];
}
@end
static id<MPSNDArrayAllocator>
allocator(BOOL temporary)
{
    static FinchMPSNDArrayAllocator *both[2];
    static dispatch_once_t once;
    dispatch_once(&once, ^{
      for (int i = 0; i < 2; i++) both[i] = [FinchMPSNDArrayAllocator new], both[i].temporary = i;
    });
    return both[temporary];
}

/* The kernels' name for a type, or -1 for those that are only copied to their own kind. */
static int
kindOf(MPSDataType t)
{
    switch ((unsigned)t) {
    case MPSDataTypeInt8: case MPSDataTypeBool: return MPSNumberInt8;
    case MPSDataTypeUInt8: return MPSNumberUInt8;
    case MPSDataTypeInt16: return MPSNumberInt16;
    case MPSDataTypeUInt16: return MPSNumberUInt16;
    case MPSDataTypeInt32: return MPSNumberInt32;
    case MPSDataTypeUInt32: return MPSNumberUInt32;
    case MPSDataTypeFloat16: return MPSNumberFloat16;
    case MPSDataTypeFloat32: return MPSNumberFloat32;
    case MPSDataTypeBFloat16: return MPSNumberBFloat16;
    default: return -1;
    }
}
static void
run(id<MTLCommandBuffer> buffer, NSString *name, NSArray *textures, const MPSCopyWork *w, NSArray *buffers, MTLSize threads)
{
    static FinchMPSKernels *all;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
      size_t length = 0;
      const void *bytes = getsectiondata(&_mh_dylib_header, "__TEXT", "__metallib", &length);
      all = [[FinchMPSKernels alloc] initWithBytes:bytes length:length];
    });
    [all run:name on:buffer label:@"MPSNDArray" textures:textures work:w length:sizeof *w buffers:buffers sampler:nil threads:threads];
}

@implementation MPSNDArray {
@public
    id<MTLBuffer> _data;                /* made when first asked for */
    BOOL _given;                        /* by who made the array */
    BOOL _packed, _shared;              /* rows without gaps; a view has the same memory */
    NSUInteger _offset;
    Shape _shape;
    NSInteger _strides[Most];           /* bytes, of the dimensions in memory */
}
@synthesize label = _label, dataType = _dataType, device = _device, parent = _parent;
+ (id<MPSNDArrayAllocator>)defaultAllocator { return allocator(NO); }
- (instancetype)initOn:(id<MTLDevice>)device type:(MPSDataType)type shape:(Shape)shape packed:(BOOL)packed
{
    MPSRequire(device, "device may not be nil");
    MPSRequire(bytesOf(type), "numbers of type 0x%x have no size in whole bytes", (unsigned)type);
    if (!(self = [super init])) return nil;
    _device = device, _dataType = type, _packed = packed, _shape = shapeOf(shape.dimensions, shape.lengths);
    NSUInteger row = _shape.lengths[0] * bytesOf(type);
    _strides[0] = (NSInteger)bytesOf(type), _strides[1] = (NSInteger)(packed ? row : (row + 15) & ~15ul);
    for (int i = 2; i < Most; i++) _strides[i] = _strides[i - 1] * (NSInteger)_shape.lengths[i - 1];
    return self;
}
- (instancetype)initWithDevice:(id<MTLDevice>)device descriptor:(MPSNDArrayDescriptor *)d
{
    MPSRequire(d, "descriptor may not be nil");
    /* (An array is laid out as the descriptor's view of it is.) */
    Shape s = {.dimensions = d->_shape.dimensions};
    for (NSUInteger i = 0; i < s.dimensions; i++) s.lengths[i] = countOf(&d->_shape, i);
    return [self initOn:device type:d.dataType shape:s packed:d.preferPackedRows];
}
- (instancetype)initWithDevice:(id<MTLDevice>)device scalar:(double)value
{
    NSUInteger one = 1;
    if ((self = [self initWithDevice:device descriptor:[MPSNDArrayDescriptor descriptorWithDataType:MPSDataTypeFloat32 dimensionCount:1 dimensionSizes:&one]])) *(float *)self.data.contents = (float)value;
    return self;
}
- (instancetype)initWithBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset descriptor:(MPSNDArrayDescriptor *)d
{
    MPSRequire(buffer, "buffer may not be nil");
    if (!(self = [self initWithDevice:buffer.device descriptor:d])) return nil;
    MPSRequire(offset <= buffer.length && self.wholeSize <= buffer.length - offset, "the array needs %lu bytes from %lu on, and the buffer has %lu", self.wholeSize, offset, buffer.length);
    _data = buffer, _given = YES, _offset = offset;
    return self;
}
/* A view of the parent, or of a copy of it. */
- (instancetype)initAsViewOf:(MPSNDArray *)a data:(MPSNDArray *)holds type:(MPSDataType)type shape:(Shape)shape strides:(const NSInteger *)strides offset:(NSUInteger)offset
{
    if (!(self = [super init])) return nil;
    _device = a.device, _parent = a, _dataType = type, _data = holds.data, _given = holds == a && a->_given, _packed = holds->_packed, _shape = shape, _offset = offset, holds->_shared = holds == a;
    memcpy(_strides, strides, sizeof _strides);
    return self;
}
- (NSUInteger)wholeSize { return (NSUInteger)_strides[Most - 1] * _shape.lengths[Most - 1]; }
- (id<MTLBuffer>)data
{
    @synchronized(self) {
        if (!_data) _data = [_device newBufferWithLength:self.wholeSize options:MTLResourceStorageModeShared];
        return _data;
    }
}
- (id<MTLBuffer>)userBuffer { return _given ? _data : nil; }
- (NSUInteger)resourceSize { return _parent || _given ? self.data.length : self.wholeSize; }
- (size_t)dataTypeSize { return bytesOf(_dataType); }
- (NSUInteger)numberOfDimensions { return _shape.dimensions; }
- (NSUInteger)lengthOfDimension:(NSUInteger)i { return i < Most ? _shape.lengths[i] : 1; }      /* (in memory's order, on macOS too) */
- (MPSNDArrayDescriptor *)descriptor
{
    MPSNDArrayDescriptor *d = [MPSNDArrayDescriptor of:_shape type:_dataType];
    d.preferPackedRows = _packed;
    return d;
}
- (NSString *)debugDescription { return [NSString stringWithFormat:@"%@ %@ of type 0x%x", self.description, [self.descriptor.getShape componentsJoinedByString:@" x "], (unsigned)_dataType]; }

/* Where the view's first number is, and its strides in its own order. */
- (NSUInteger)start:(NSInteger *)strides
{
    NSInteger at = (NSInteger)_offset;
    for (int i = 0; i < Most; i++) at += (NSInteger)_shape.slices[i].start * _strides[i], strides[i] = _strides[_shape.order[i]];
    return (NSUInteger)at;
}

/* --- views --- */

- (BOOL)contiguous
{
    NSInteger next = (NSInteger)self.dataTypeSize;
    for (int i = 0; i < Most; i++) {
        if (_shape.order[i] != i || _shape.slices[i].start || _shape.slices[i].length != _shape.lengths[i] || (_shape.lengths[i] > 1 && _strides[i] != next)) return NO;
        next *= (NSInteger)_shape.lengths[i];
    }
    return YES;
}
/* It in the same memory, or nil when that can't be. */
- (MPSNDArray *)alias:(MPSNDArrayDescriptor *)d
{
    if (bytesOf(d.dataType) != self.dataTypeSize) return nil;
    const Shape *to = &d->_shape;
    if (!memcmp(to->lengths, _shape.lengths, sizeof to->lengths) && to->dimensions >= _shape.dimensions)
        return [[MPSNDArray alloc] initAsViewOf:self data:self type:d.dataType shape:*to strides:_strides offset:_offset];
    if (!self.contiguous) return nil;
    NSInteger strides[Most] = {(NSInteger)self.dataTypeSize};
    for (int i = 1; i < Most; i++) strides[i] = strides[i - 1] * (NSInteger)to->lengths[i - 1];
    return [[MPSNDArray alloc] initAsViewOf:self data:self type:d.dataType shape:*to strides:strides offset:_offset];
}
- (MPSNDArray *)arrayViewWithDescriptor:(MPSNDArrayDescriptor *)d
{
    MPSRequire(d, "descriptor may not be nil");
    return [self alias:d];
}
- (MPSNDArray *)arrayViewWithCommandBuffer:(id<MTLCommandBuffer>)buffer descriptor:(MPSNDArrayDescriptor *)d aliasing:(MPSAliasingStrategy)aliasing
{
    MPSRequire(buffer && d, "there must be a command buffer and a descriptor");
    BOOL must = (aliasing & MPSAliasingStrategyShallAlias) != 0, never = (aliasing & MPSAliasingStrategyShallNotAlias) != 0;
    if (must && never) return nil;
    MPSNDArray *view = never ? nil : [self alias:d];
    if (view) FinchMPSWasRead(self);
    if (view || must || bytesOf(d.dataType) != self.dataTypeSize) return view;
    /* A copy: of the slices in their new order, or of all in this order for another shape. */
    MPSNDArray *source = self;
    if (!memcmp(d->_shape.lengths, _shape.lengths, sizeof _shape.lengths) && d->_shape.dimensions >= _shape.dimensions) source = [[MPSNDArray alloc] initAsViewOf:self data:self type:_dataType shape:d->_shape strides:_strides offset:_offset];
    MPSRequire(numbersOf(&source->_shape) == numbersOf(&d->_shape), "%lu numbers can't be seen as %lu", numbersOf(&source->_shape), numbersOf(&d->_shape));
    d = [MPSNDArrayDescriptor of:d->_shape type:d.dataType], d.preferPackedRows = YES;
    MPSNDArray *made = [[MPSNDArray alloc] initWithDevice:_device descriptor:d];
    /* (The shapes may differ, so it goes through a buffer without gaps if there are any.) */
    NSInteger from[Most], to[Most];
    NSUInteger at = [source start:from];
    [made start:to];
    BOOL same = YES;
    for (int i = 0; i < Most; i++) same &= countOf(&source->_shape, (NSUInteger)i) == countOf(&made->_shape, (NSUInteger)i);
    if (same) copyNumbers(buffer, self.data, at, from, self.dataType, made.data, 0, to, self.dataType, &made->_shape);
    else {
        NSInteger dense[2][Most];
        packed(&source->_shape, self.dataTypeSize, dense[0]), packed(&made->_shape, self.dataTypeSize, dense[1]);
        FinchMPSPool *pool = [FinchMPSPool poolOf:buffer];
        id<MTLBuffer> between = [pool bufferOfLength:numbersOf(&made->_shape) * self.dataTypeSize];
        copyNumbers(buffer, self.data, at, from, self.dataType, between, 0, dense[0], self.dataType, &source->_shape);
        copyNumbers(buffer, between, 0, dense[1], self.dataType, made.data, 0, to, self.dataType, &made->_shape);
        [pool giveBack:between];
    }
    FinchMPSWasRead(self);
    return [[MPSNDArray alloc] initAsViewOf:self data:made type:d.dataType shape:made->_shape strides:made->_strides offset:0];
}
- (MPSNDArray *)arrayViewWithShape:(MPSShape *)shape strides:(MPSShape *)strides
{
    NSUInteger n = shape ? shape.count : _shape.dimensions, lengths[Most], steps[Most];
    MPSRequire(n <= Most, "there may be no more than 16 dimensions, not %lu", n);
    if (strides.count < n) return nil;
    for (NSUInteger i = 0; i < n; i++) lengths[i] = shape ? shape[n - 1 - i].unsignedIntegerValue : countOf(&_shape, i), steps[i] = strides[strides.count - 1 - i].unsignedIntegerValue;
    return [self arrayViewWithDimensionCount:n dimensionSizes:lengths strides:steps];
}
- (MPSNDArray *)arrayViewWithDimensionCount:(NSUInteger)n dimensionSizes:(const NSUInteger *)lengths strides:(const NSUInteger *)steps
{
    if (!self.contiguous || (n && steps[0] != 1)) return nil;
    Shape s = shapeOf(n, lengths);
    NSInteger strides[Most];
    NSUInteger last = 0;
    for (NSUInteger i = 0; i < Most; i++) {
        if (i && i < n && steps[i] < steps[i - 1]) return nil;
        strides[i] = i < n ? (NSInteger)(steps[i] * self.dataTypeSize) : i ? strides[i - 1] * (NSInteger)s.lengths[i - 1] : (NSInteger)self.dataTypeSize;
        if (i < n && __builtin_add_overflow(last, (lengths[i] - 1) * steps[i], &last)) return nil;
    }
    if (last >= numbersOf(&_shape)) return nil;
    /* (A row is as long as to the next one.) */
    if (n > 1 && steps[1] > s.lengths[0]) s.lengths[0] = steps[1];
    return [[MPSNDArray alloc] initAsViewOf:self data:self type:_dataType shape:s strides:strides offset:_offset];
}

/* --- copies --- */

/* Strides without gaps, in a shape's own order. */
static void
packed(const Shape *s, size_t size, NSInteger *strides)
{
    strides[0] = (NSInteger)size;
    for (NSUInteger i = 1; i < Most; i++) strides[i] = strides[i - 1] * (NSInteger)countOf(s, i - 1);
}
static void
copyNumbers(id<MTLCommandBuffer> buffer, id<MTLBuffer> from, NSUInteger at, const NSInteger *steps, MPSDataType type, id<MTLBuffer> to, NSUInteger toAt, const NSInteger *toSteps, MPSDataType toType, const Shape *s)
{
    MPSCopyWork w = {.dimensions = Most};
    if (type == toType) w.fromKind = MPSNumberRaw8, w.toKind = (unsigned)bytesOf(type);
    else {
        int a = kindOf(type), b = kindOf(toType);
        MPSRequire(a >= 0 && b >= 0, "numbers of type 0x%x can't be converted to type 0x%x yet", (unsigned)type, (unsigned)toType);
        w.fromKind = (unsigned)a, w.toKind = (unsigned)b;
    }
    NSUInteger rest = 1;
    for (NSUInteger i = 0; i < Most; i++) {
        w.lengths[i] = (unsigned)countOf(s, i);
        MPSRequire(steps[i] == (int)steps[i] && toSteps[i] == (int)toSteps[i], "strides must be less than 2^31 bytes");
        w.from[i] = (int)steps[i], w.to[i] = (int)toSteps[i];
        if (i > 1) rest *= w.lengths[i];
    }
    run(buffer, @"copyNumbers", @[], &w, @[[FinchMPSPart of:from at:at], [FinchMPSPart of:to at:toAt]], MTLSizeMake(w.lengths[0], w.lengths[1], rest));
}
/* The strides of a caller's buffer. macOS takes one for each dimension, beginning with the first, though its header speaks of one less; without any, numbers
   are as far apart as the array's own are, whatever type the buffer has. */
- (void)strides:(NSInteger *)to given:(const NSInteger *)given type:(MPSDataType)type
{
    packed(&_shape, MAX(self.dataTypeSize, bytesOf(type)), to);
    for (NSUInteger i = 0; given && i < _shape.dimensions; i++) to[i] = given[i];
}
- (void)buffer:(id<MTLBuffer>)b offset:(NSUInteger)offset strides:(const NSInteger *)strides type:(MPSDataType)type
{
    NSInteger low = (NSInteger)offset, high = (NSInteger)offset + (NSInteger)bytesOf(type);
    for (NSUInteger i = 0; i < Most; i++) {
        NSInteger all = (NSInteger)(countOf(&_shape, i) - 1) * strides[i];
        if (all < 0) low += all;
        else high += all;
    }
    MPSRequire(low >= 0 && high <= (NSInteger)b.length, "the numbers are from byte %ld to %ld, and the buffer has %lu", low, high, b.length);
}
- (void)exportDataWithCommandBuffer:(id<MTLCommandBuffer>)buffer toBuffer:(id<MTLBuffer>)to destinationDataType:(MPSDataType)type offset:(NSUInteger)offset rowStrides:(NSInteger *)given
{
    MPSRequire(buffer && to, "there must be a command buffer and a buffer");
    NSInteger mine[Most], theirs[Most];
    NSUInteger at = [self start:mine];
    [self strides:theirs given:given type:type];
    [self buffer:to offset:offset strides:theirs type:type];
    /* (On macOS too this isn't one of a temporary array's reads, and a view for a command buffer is.) */
    copyNumbers(buffer, self.data, at, mine, _dataType, to, offset, theirs, type, &_shape);
}
- (void)importDataWithCommandBuffer:(id<MTLCommandBuffer>)buffer fromBuffer:(id<MTLBuffer>)from sourceDataType:(MPSDataType)type offset:(NSUInteger)offset rowStrides:(NSInteger *)given
{
    MPSRequire(buffer && from, "there must be a command buffer and a buffer");
    NSInteger mine[Most], theirs[Most];
    NSUInteger at = [self start:mine];
    [self strides:theirs given:given type:type];
    [self buffer:from offset:offset strides:theirs type:type];
    copyNumbers(buffer, from, offset, theirs, type, self.data, at, mine, _dataType, &_shape);
}
/* Dimensions are channels, x, y, and the images of the batch. */
- (void)images:(MPSImageBatch *)images on:(id<MTLCommandBuffer>)buffer offset:(MPSImageCoordinate)offset out:(BOOL)out
{
    MPSRequire(buffer && images.count, "there must be a command buffer and images");
    MPSRequire(!(offset.channel & 3), "offset.channel (%lu) must be a multiple of 4", offset.channel);
    int kind = kindOf(_dataType);
    MPSRequire(kind >= 0, "numbers of type 0x%x can't be converted to an image's yet", (unsigned)_dataType);
    NSUInteger channels = countOf(&_shape, 0), width = countOf(&_shape, 1), height = countOf(&_shape, 2), count = countOf(&_shape, 3);
    for (NSUInteger i = 4; i < Most; i++) MPSRequire(countOf(&_shape, i) == 1, "an array for images has no more than 4 dimensions");
    MPSRequire(count <= images.count, "the array is of %lu images, and there are %lu", count, images.count);
    NSInteger mine[Most];
    NSUInteger at = [self start:mine];
    MPSCopyWork w = {.fromKind = (unsigned)kind, .toKind = (unsigned)kind, .x = (unsigned)offset.x, .y = (unsigned)offset.y};
    for (int i = 0; i < Most; i++) w.from[i] = w.to[i] = (int)mine[i];
    for (NSUInteger n = 0; n < count; n++) {
        MPSImage *image = images[n];
        MPSRequire(offset.x + width <= image.width && offset.y + height <= image.height && offset.channel + channels <= image.featureChannels, "the array's %lu x %lu x %lu numbers don't fit the image at its offset", channels,
                   width, height);
        id<MTLTexture> t = image.texture;
        for (NSUInteger c = 0; c < channels; c += 4) {
            NSUInteger slice = (offset.channel + c) / 4;
            id<MTLTexture> one = t.textureType == MTLTextureType2D ? t : [t newTextureViewWithPixelFormat:t.pixelFormat textureType:MTLTextureType2D levels:NSMakeRange(0, 1) slices:NSMakeRange(slice, 1)];
            w.image = (unsigned)n, w.channel = (unsigned)c, w.channels = (unsigned)MIN(channels - c, 4u);
            run(buffer, out ? @"toImage" : @"fromImage", @[one], &w, @[[FinchMPSPart of:self.data at:at]], MTLSizeMake(width, height, 1));
        }
        if (!out) FinchMPSWasRead(image);
    }
}
- (void)exportDataWithCommandBuffer:(id<MTLCommandBuffer>)buffer toImages:(MPSImageBatch *)images offset:(MPSImageCoordinate)offset { [self images:images on:buffer offset:offset out:YES]; }
- (void)importDataWithCommandBuffer:(id<MTLCommandBuffer>)buffer fromImages:(MPSImageBatch *)images offset:(MPSImageCoordinate)offset { [self images:images on:buffer offset:offset out:NO]; }

/* By the processor, at once. */
- (void)bytes:(char *)theirs strides:(const NSInteger *)given in:(BOOL)in
{
    MPSRequire(theirs, "buffer may not be NULL");
    NSInteger mine[Most], steps[Most];
    char *data = (char *)self.data.contents + [self start:mine];
    size_t size = self.dataTypeSize;
    packed(&_shape, size, steps);
    for (NSUInteger i = 0; given && i < _shape.dimensions; i++) steps[i] = given[i];
    NSUInteger row = countOf(&_shape, 0), rows = numbersOf(&_shape) / row;
    BOOL dense = mine[0] == (NSInteger)size && steps[0] == (NSInteger)size;
    for (NSUInteger r = 0; r < rows; r++) {
        char *a = data, *b = theirs;
        for (NSUInteger i = 1, rest = r; i < Most && rest; i++) {
            NSUInteger n = countOf(&_shape, i), k = rest % n;
            rest /= n, a += (NSInteger)k * mine[i], b += (NSInteger)k * steps[i];
        }
        for (NSUInteger i = 0; i < (dense ? 1 : row); i++, a += mine[0], b += steps[0]) memcpy(in ? a : b, in ? b : a, dense ? size * row : size);
    }
}
- (void)readBytes:(void *)buffer strideBytes:(NSInteger *)strides { [self bytes:buffer strides:strides in:NO]; }
- (void)writeBytes:(void *)buffer strideBytes:(NSInteger *)strides { [self bytes:buffer strides:strides in:YES]; }
/* (All memory is shared.) */
- (void)synchronizeOnCommandBuffer:(id<MTLCommandBuffer>)buffer { MPSRequire(buffer, "there must be a command buffer"); }
@end

@implementation MPSTemporaryNDArray {
    FinchMPSPool *_pool;
}
@synthesize readCount = _readCount;
+ (id<MPSNDArrayAllocator>)defaultAllocator { return allocator(YES); }
+ (instancetype)temporaryNDArrayWithCommandBuffer:(id<MTLCommandBuffer>)buffer descriptor:(MPSNDArrayDescriptor *)d
{
    MPSRequire(buffer && d, "there must be a command buffer and a descriptor");
    Shape s = {.dimensions = d->_shape.dimensions};
    for (NSUInteger i = 0; i < s.dimensions; i++) s.lengths[i] = countOf(&d->_shape, i);
    MPSTemporaryNDArray *a = [[self alloc] initOn:buffer.device type:d.dataType shape:s packed:d.preferPackedRows];
    a->_pool = [FinchMPSPool poolOf:buffer], a->_readCount = 1;
    return a;
}
- (id<MTLBuffer>)data
{
    @synchronized(self) {
        MPSRequire(_readCount, "a temporary array was used after its readCount had reached 0");
        if (!_data) _data = [_pool bufferOfLength:self.wholeSize];
        return _data;
    }
}
- (void)setReadCount:(NSUInteger)n
{
    if (n == _readCount) return;
    MPSRequire(_readCount, "readCount may not change once it is 0");
    if (!(_readCount = n) && _data) {
        if (!_shared) [_pool giveBack:_data];       /* (else a view of it may still be in use) */
        _data = nil;
    }
}
@end
