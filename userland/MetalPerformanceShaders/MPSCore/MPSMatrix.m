// SPDX-License-Identifier: MIT OR Apache-2.0
// Matrices and vectors: numbers in a buffer, and how they lie there.
#import "MPSFinch.h"

/* Four numbers' worth of bytes, 16 for halves; one alone needs no more than itself. */
static size_t
stride(NSUInteger n, MPSDataType type)
{
    size_t size = MPSSizeofMPSDataType(type);
    if (n <= 1) return n * size;
    size_t to = type == MPSDataTypeFloat16 ? 16 : 4 * size;
    return (n * size + to - 1) / to * to;
}
static void
synchronize(id<MTLBuffer> data, id<MTLCommandBuffer> buffer)
{
    if (data.storageMode != MTLStorageModeManaged) return;
    id<MTLBlitCommandEncoder> e = [buffer blitCommandEncoder];
    [e synchronizeResource:data], [e endEncoding];
}

@implementation MPSMatrixDescriptor
@synthesize rows = _rows, columns = _columns, matrices = _matrices, dataType = _dataType, rowBytes = _rowBytes, matrixBytes = _matrixBytes;
+ (instancetype)matrixDescriptorWithDimensions:(NSUInteger)rows columns:(NSUInteger)columns rowBytes:(NSUInteger)rowBytes dataType:(MPSDataType)type
{
    return [self matrixDescriptorWithRows:rows columns:columns rowBytes:rowBytes dataType:type];
}
+ (instancetype)matrixDescriptorWithRows:(NSUInteger)rows columns:(NSUInteger)columns rowBytes:(NSUInteger)rowBytes dataType:(MPSDataType)type
{
    return [self matrixDescriptorWithRows:rows columns:columns matrices:1 rowBytes:rowBytes matrixBytes:rows * rowBytes dataType:type];
}
+ (instancetype)matrixDescriptorWithRows:(NSUInteger)rows columns:(NSUInteger)columns matrices:(NSUInteger)matrices rowBytes:(NSUInteger)rowBytes
                             matrixBytes:(NSUInteger)matrixBytes dataType:(MPSDataType)type
{
    MPSMatrixDescriptor *d = [self new];
    d->_rows = rows, d->_columns = columns, d->_matrices = matrices, d->_rowBytes = rowBytes, d->_matrixBytes = matrixBytes, d->_dataType = type;
    return d;
}
+ (size_t)rowBytesFromColumns:(NSUInteger)columns dataType:(MPSDataType)type { return stride(columns, type); }
+ (size_t)rowBytesForColumns:(NSUInteger)columns dataType:(MPSDataType)type { return stride(columns, type); }
@end

@implementation MPSVectorDescriptor
@synthesize length = _length, vectors = _vectors, dataType = _dataType, vectorBytes = _vectorBytes;
+ (instancetype)vectorDescriptorWithLength:(NSUInteger)length dataType:(MPSDataType)type
{
    return [self vectorDescriptorWithLength:length vectors:1 vectorBytes:length * MPSSizeofMPSDataType(type) dataType:type];
}
+ (instancetype)vectorDescriptorWithLength:(NSUInteger)length vectors:(NSUInteger)vectors vectorBytes:(NSUInteger)bytes dataType:(MPSDataType)type
{
    MPSVectorDescriptor *d = [self new];
    d->_length = length, d->_vectors = vectors, d->_vectorBytes = bytes, d->_dataType = type;
    return d;
}
+ (size_t)vectorBytesForLength:(NSUInteger)length dataType:(MPSDataType)type { return stride(length, type); }
@end

@interface MPSMatrix ()
- (instancetype)initWithDescriptor:(MPSMatrixDescriptor *)d device:(id<MTLDevice>)device buffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset;
@end
@implementation MPSMatrix {
@protected
    id<MTLBuffer> _data;
}
@synthesize device = _device, rows = _rows, columns = _columns, matrices = _matrices, dataType = _dataType, rowBytes = _rowBytes, matrixBytes = _matrixBytes, offset = _offset;
- (instancetype)initWithDescriptor:(MPSMatrixDescriptor *)d device:(id<MTLDevice>)device buffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset
{
    MPSRequire(d && device, "there must be a descriptor, and a buffer or a device");
    size_t size = MPSSizeofMPSDataType(d.dataType);
    MPSRequire(size && d.rows && d.columns && d.matrices, "rows, columns, matrices and the size of a number may not be 0");
    MPSRequire(d.rowBytes % size == 0 && d.rowBytes >= d.columns * size, "rowBytes (%lu) must be a multiple of the size of a number and hold %lu of them", d.rowBytes, d.columns);
    MPSRequire(d.matrices == 1 || (d.matrixBytes % d.rowBytes == 0 && d.matrixBytes >= d.rows * d.rowBytes), "matrixBytes (%lu) must be a multiple of rowBytes and hold all rows", d.matrixBytes);
    NSUInteger last = offset + (d.matrices - 1) * d.matrixBytes + (d.rows - 1) * d.rowBytes + d.columns * size;
    MPSRequire(!buffer || last <= buffer.length, "the buffer of %lu bytes is too short: %lu are needed", buffer.length, last);
    if ((self = [super init])) {
        _device = device, _data = buffer, _offset = offset;
        _rows = d.rows, _columns = d.columns, _matrices = d.matrices, _dataType = d.dataType, _rowBytes = d.rowBytes, _matrixBytes = d.matrixBytes;
    }
    return self;
}
- (instancetype)initWithBuffer:(id<MTLBuffer>)buffer descriptor:(MPSMatrixDescriptor *)d { return [self initWithBuffer:buffer offset:0 descriptor:d]; }
- (instancetype)initWithBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset descriptor:(MPSMatrixDescriptor *)d
{
    return [self initWithDescriptor:d device:buffer.device buffer:buffer offset:offset];
}
- (instancetype)initWithDevice:(id<MTLDevice>)device descriptor:(MPSMatrixDescriptor *)d { return [self initWithDescriptor:d device:device buffer:nil offset:0]; }
- (NSUInteger)length { return _matrices * MAX(_matrixBytes, _rows * _rowBytes); }
- (id<MTLBuffer>)data
{
    @synchronized(self) {
        if (!_data) _data = [_device newBufferWithLength:self.length options:MTLResourceStorageModeShared];
        return _data;
    }
}
- (void)synchronizeOnCommandBuffer:(id<MTLCommandBuffer>)buffer { synchronize(self.data, buffer); }
- (NSUInteger)resourceSize { return _data ? _data.allocatedSize : self.length; }
@end

@interface MPSVector ()
- (instancetype)initWithDescriptor:(MPSVectorDescriptor *)d device:(id<MTLDevice>)device buffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset;
@end
@implementation MPSVector {
@protected
    id<MTLBuffer> _data;
}
@synthesize device = _device, length = _length, vectors = _vectors, dataType = _dataType, vectorBytes = _vectorBytes, offset = _offset;
- (instancetype)initWithDescriptor:(MPSVectorDescriptor *)d device:(id<MTLDevice>)device buffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset
{
    MPSRequire(d && device, "there must be a descriptor, and a buffer or a device");
    size_t size = MPSSizeofMPSDataType(d.dataType);
    MPSRequire(size && d.length && d.vectors, "length, vectors and the size of a number may not be 0");
    MPSRequire(d.vectors == 1 || (d.vectorBytes % size == 0 && d.vectorBytes >= d.length * size), "vectorBytes (%lu) must be a multiple of the size of a number and hold %lu of them", d.vectorBytes, d.length);
    NSUInteger last = offset + (d.vectors - 1) * d.vectorBytes + d.length * size;
    MPSRequire(!buffer || last <= buffer.length, "the buffer of %lu bytes is too short: %lu are needed", buffer.length, last);
    if ((self = [super init])) {
        _device = device, _data = buffer, _offset = offset;
        _length = d.length, _vectors = d.vectors, _dataType = d.dataType, _vectorBytes = d.vectorBytes;
    }
    return self;
}
- (instancetype)initWithBuffer:(id<MTLBuffer>)buffer descriptor:(MPSVectorDescriptor *)d { return [self initWithBuffer:buffer offset:0 descriptor:d]; }
- (instancetype)initWithBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset descriptor:(MPSVectorDescriptor *)d
{
    return [self initWithDescriptor:d device:buffer.device buffer:buffer offset:offset];
}
- (instancetype)initWithDevice:(id<MTLDevice>)device descriptor:(MPSVectorDescriptor *)d { return [self initWithDescriptor:d device:device buffer:nil offset:0]; }
- (NSUInteger)bytes { return _vectors * MAX(_vectorBytes, _length * MPSSizeofMPSDataType(_dataType)); }
- (id<MTLBuffer>)data
{
    @synchronized(self) {
        if (!_data) _data = [_device newBufferWithLength:self.bytes options:MTLResourceStorageModeShared];
        return _data;
    }
}
- (void)synchronizeOnCommandBuffer:(id<MTLCommandBuffer>)buffer { synchronize(self.data, buffer); }
- (NSUInteger)resourceSize { return _data ? _data.allocatedSize : self.bytes; }
@end

/* --- temporary ones --- */

#define TEMPORARY(Whole, LENGTH)                                                                                                                                \
    {                                                                                                                                                          \
        FinchMPSPool *_pool;                                                                                                                                   \
    }                                                                                                                                                          \
    @synthesize readCount = _readCount;                                                                                                                        \
    -(id<MTLBuffer>)data                                                                                                                                       \
    {                                                                                                                                                          \
        MPSRequire(_readCount, "the memory of a temporary object is gone once its readCount is 0");                                                            \
        @synchronized(self) {                                                                                                                                  \
            if (!_data) _data = [_pool bufferOfLength:LENGTH];                                                                                                 \
            return _data;                                                                                                                                      \
        }                                                                                                                                                      \
    }                                                                                                                                                          \
    -(void)setReadCount : (NSUInteger)n                                                                                                                        \
    {                                                                                                                                                          \
        if (n == _readCount) return;                                                                                                                           \
        MPSRequire(_readCount, "readCount may not change once it is 0");                                                                                       \
        if (!(_readCount = n)) [_pool giveBack:_data], _data = nil;                                                                                            \
    }

@implementation MPSTemporaryMatrix
TEMPORARY(MPSMatrix, self.length)
+ (instancetype)temporaryMatrixWithCommandBuffer:(id<MTLCommandBuffer>)buffer matrixDescriptor:(MPSMatrixDescriptor *)d
{
    MPSTemporaryMatrix *m = [[self alloc] initWithDescriptor:d device:buffer.device buffer:nil offset:0];
    m->_pool = [FinchMPSPool poolOf:buffer], m->_readCount = 1;
    return m;
}
/* (Only a hint.) */
+ (void)prefetchStorageWithCommandBuffer:(id<MTLCommandBuffer>)buffer matrixDescriptorList:(NSArray<MPSMatrixDescriptor *> *)list {}
@end

@implementation MPSTemporaryVector
TEMPORARY(MPSVector, self.bytes)
+ (instancetype)temporaryVectorWithCommandBuffer:(id<MTLCommandBuffer>)buffer descriptor:(MPSVectorDescriptor *)d
{
    MPSTemporaryVector *v = [[self alloc] initWithDescriptor:d device:buffer.device buffer:nil offset:0];
    v->_pool = [FinchMPSPool poolOf:buffer], v->_readCount = 1;
    return v;
}
+ (void)prefetchStorageWithCommandBuffer:(id<MTLCommandBuffer>)buffer descriptorList:(NSArray<MPSVectorDescriptor *> *)list {}
@end
