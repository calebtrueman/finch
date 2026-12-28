// SPDX-License-Identifier: MIT OR Apache-2.0
// Products, copies, decompositions, solutions, softmax and the largest values of matrices.
#import "MPSMatrixFinch.h"
#import <mach-o/getsect.h>

extern const struct mach_header_64 _mh_dylib_header;

void
FinchMPSMatrixRun(MPSKernel *k, id<MTLCommandBuffer> buffer, NSString *name, const MPSMatrixWork *w, NSArray *buffers, NSUInteger x, NSUInteger y, NSUInteger z)
{
    static FinchMPSKernels *all;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        unsigned long length = 0;
        const void *bytes = getsectiondata(&_mh_dylib_header, "__TEXT", "__metallib", &length);
        all = [[FinchMPSKernels alloc] initWithBytes:bytes length:length];
    });
    [all run:name on:buffer label:k.label ?: NSStringFromClass(k.class) textures:nil work:w length:sizeof *w buffers:buffers sampler:nil threads:MTLSizeMake(x, y, z)];
}
#define run FinchMPSMatrixRun

/* --- shared --- */

static unsigned
kind(MPSDataType t)
{
    return t == MPSDataTypeFloat32 ? 0 : t == MPSDataTypeFloat16 ? 1 : t == MPSDataTypeInt16 ? 2 : 3;
}
static void
floats(MPSDataType t)
{
    MPSRequire(t == MPSDataTypeFloat32 || t == MPSDataTypeFloat16, "the numbers must be 32-bit or 16-bit floats");
}
/* A matrix from an origin and a member of its batch on. It must have as many rows and columns from there. */
static MPSGrid
grid(MPSMatrix *m, MTLOrigin o, NSUInteger start, NSUInteger rows, NSUInteger columns)
{
    MPSRequire(m, "a matrix is missing");
    MPSRequire(o.z == 0, "the z value of an origin must be 0");
    MPSRequire(start < m.matrices, "batchStart (%lu) is beyond the %lu matrices", start, m.matrices);
    MPSRequire(o.x + rows <= m.rows && o.y + columns <= m.columns, "%lu x %lu numbers from [%lu, %lu] on aren't in a matrix of %lu x %lu", rows, columns, o.x, o.y, m.rows, m.columns);
    size_t size = MPSSizeofMPSDataType(m.dataType);
    NSUInteger row = m.rowBytes / size, matrix = m.matrixBytes / size;
    return (MPSGrid){.at = (unsigned)(start * matrix + o.x * row + o.y), .row = (unsigned)row, .matrix = (unsigned)matrix, .kind = kind(m.dataType)};
}
static MPSGrid
line(MPSVector *v, MTLOrigin o, NSUInteger start, NSUInteger length)
{
    MPSRequire(v, "a vector is missing");
    MPSRequire(o.y == 0 && o.z == 0, "the y and z values of a vector's origin must be 0");
    MPSRequire(start < v.vectors, "batchStart (%lu) is beyond the %lu vectors", start, v.vectors);
    MPSRequire(o.x + length <= v.length, "%lu numbers from %lu on aren't in a vector of %lu", length, o.x, v.length);
    size_t size = MPSSizeofMPSDataType(v.dataType);
    NSUInteger vector = v.vectorBytes / size;
    return (MPSGrid){.at = (unsigned)(start * vector + o.x), .row = 1, .matrix = (unsigned)vector, .kind = kind(v.dataType)};
}
static FinchMPSPart *part(id m) { return [FinchMPSPart of:((MPSMatrix *)m).data at:((MPSMatrix *)m).offset]; }      /* (vectors have both too) */
/* How many of a batch there are to do. */
static unsigned
batch(NSUInteger start, NSUInteger size, NSUInteger a, NSUInteger b, NSUInteger c)
{
    NSUInteger all = MIN(MIN(a, b), c);
    return all > start ? (unsigned)MIN(all - start, size) : 0;
}
static id<MTLBuffer> spare(id<MTLCommandBuffer> buffer) { return [[FinchMPSPool poolOf:buffer] bufferOfLength:16]; }
/* The source, where the result will be, unless it's there. */
static void
take(MPSKernel *k, id<MTLCommandBuffer> buffer, MPSMatrix *from, MPSMatrix *to, MPSGrid a, MPSGrid b, NSUInteger rows, NSUInteger columns, unsigned matrices)
{
    if (from.data == to.data && from.offset == to.offset && a.at == b.at) return;
    MPSMatrixWork w = {.a = a, .b = b};
    run(k, buffer, @"taken", &w, @[part(from), part(to)], columns, rows, matrices);
}

static void
originTo(NSCoder *c, NSString *name, MTLOrigin o, NSString *z)
{
    [c encodeInteger:(NSInteger)o.x forKey:[name stringByAppendingString:@".x"]], [c encodeInteger:(NSInteger)o.y forKey:[name stringByAppendingString:@".y"]];
    [c encodeInteger:(NSInteger)o.z forKey:z ?: [name stringByAppendingString:@".z"]];
}
static MTLOrigin
originFrom(NSCoder *c, NSString *name, NSString *z)
{
    return MTLOriginMake((NSUInteger)[c decodeIntegerForKey:[name stringByAppendingString:@".x"]], (NSUInteger)[c decodeIntegerForKey:[name stringByAppendingString:@".y"]],
                         (NSUInteger)[c decodeIntegerForKey:z ?: [name stringByAppendingString:@".z"]]);
}
/* macOS's archives leave out what a kernel was made with, and what comes back from them is of no use. Finch's have it too. */
static void
shapeTo(NSCoder *c, MPSMade s)
{
    if (!s.rows) return;
    [c encodeInteger:(NSInteger)s.rows forKey:@"Finch.rows"], [c encodeInteger:(NSInteger)s.columns forKey:@"Finch.columns"], [c encodeInteger:(NSInteger)s.sides forKey:@"Finch.sides"];
    [c encodeInteger:s.lower | s.turned << 1 | s.right << 2 | s.unit << 3 forKey:@"Finch.flags"], [c encodeDouble:s.alpha forKey:@"Finch.alpha"], [c encodeDouble:s.beta forKey:@"Finch.beta"];
}
static MPSMade
shapeFrom(NSCoder *c)
{
    NSInteger f = [c decodeIntegerForKey:@"Finch.flags"];
    return (MPSMade){(NSUInteger)[c decodeIntegerForKey:@"Finch.rows"], (NSUInteger)[c decodeIntegerForKey:@"Finch.columns"], (NSUInteger)[c decodeIntegerForKey:@"Finch.sides"], f & 1, f >> 1 & 1, f >> 2 & 1,
        f >> 3 & 1, [c decodeDoubleForKey:@"Finch.alpha"], [c decodeDoubleForKey:@"Finch.beta"]};
}

@implementation MPSMatrixUnaryKernel
@synthesize sourceMatrixOrigin = _sourceMatrixOrigin, resultMatrixOrigin = _resultMatrixOrigin, batchStart = _batchStart, batchSize = _batchSize;
- (instancetype)initWithDevice:(id<MTLDevice>)device
{
    if ((self = [super initWithDevice:device])) _batchSize = NSUIntegerMax;
    return self;
}
- (instancetype)initWithCoder:(NSCoder *)c device:(id<MTLDevice>)device
{
    if ((self = [super initWithCoder:c device:device])) {
        _sourceMatrixOrigin = originFrom(c, @"MPSMatrixUnaryKernel.sourceMatrixOrigin", nil), _resultMatrixOrigin = originFrom(c, @"MPSMatrixUnaryKernel.resultMatrixOrigin", nil);
        _batchStart = (NSUInteger)[c decodeIntegerForKey:@"MPSMatrixUnaryKernel.batchStart"], _batchSize = (NSUInteger)[c decodeIntegerForKey:@"MPSMatrixUnaryKernel.batchSize"];
        _shape = shapeFrom(c);
    }
    return self;
}
- (void)encodeWithCoder:(NSCoder *)c
{
    [super encodeWithCoder:c];
    originTo(c, @"MPSMatrixUnaryKernel.sourceMatrixOrigin", _sourceMatrixOrigin, nil), originTo(c, @"MPSMatrixUnaryKernel.resultMatrixOrigin", _resultMatrixOrigin, nil);
    [c encodeInteger:(NSInteger)_batchStart forKey:@"MPSMatrixUnaryKernel.batchStart"], [c encodeInteger:(NSInteger)_batchSize forKey:@"MPSMatrixUnaryKernel.batchSize"];
    shapeTo(c, _shape);
}
- (instancetype)copyWithZone:(NSZone *)zone device:(id<MTLDevice>)device
{
    MPSMatrixUnaryKernel *k = [super copyWithZone:zone device:device];
    k->_sourceMatrixOrigin = _sourceMatrixOrigin, k->_resultMatrixOrigin = _resultMatrixOrigin, k->_batchStart = _batchStart, k->_batchSize = _batchSize, k->_shape = _shape;
    return k;
}
@end

@implementation MPSMatrixBinaryKernel
@synthesize primarySourceMatrixOrigin = _primarySourceMatrixOrigin, secondarySourceMatrixOrigin = _secondarySourceMatrixOrigin, resultMatrixOrigin = _resultMatrixOrigin, batchStart = _batchStart, batchSize = _batchSize;
- (instancetype)initWithDevice:(id<MTLDevice>)device
{
    if ((self = [super initWithDevice:device])) _batchSize = NSUIntegerMax;
    return self;
}
/* (The names are macOS's.) */
- (instancetype)initWithCoder:(NSCoder *)c device:(id<MTLDevice>)device
{
    if ((self = [super initWithCoder:c device:device])) {
        _primarySourceMatrixOrigin = originFrom(c, @"MPSMatrixUnaryKernel.primarySourceMatrixOrigin", nil), _secondarySourceMatrixOrigin = originFrom(c, @"MPSMatrixUnaryKernel.secondarySourceMatrixOrigin", nil);
        _resultMatrixOrigin = originFrom(c, @"MPSMatrixUnaryKernel.resultMatrixOrigin", nil);
        _batchStart = (NSUInteger)[c decodeIntegerForKey:@"MPSMatrixUnaryKernel.batchStart"], _batchSize = (NSUInteger)[c decodeIntegerForKey:@"MPSMatrixUnaryKernel.batchSize"];
        _shape = shapeFrom(c);
    }
    return self;
}
- (void)encodeWithCoder:(NSCoder *)c
{
    [super encodeWithCoder:c];
    originTo(c, @"MPSMatrixUnaryKernel.primarySourceMatrixOrigin", _primarySourceMatrixOrigin, nil), originTo(c, @"MPSMatrixUnaryKernel.secondarySourceMatrixOrigin", _secondarySourceMatrixOrigin, nil);
    originTo(c, @"MPSMatrixUnaryKernel.resultMatrixOrigin", _resultMatrixOrigin, nil);
    [c encodeInteger:(NSInteger)_batchStart forKey:@"MPSMatrixUnaryKernel.batchStart"], [c encodeInteger:(NSInteger)_batchSize forKey:@"MPSMatrixUnaryKernel.batchSize"];
    shapeTo(c, _shape);
}
- (instancetype)copyWithZone:(NSZone *)zone device:(id<MTLDevice>)device
{
    MPSMatrixBinaryKernel *k = [super copyWithZone:zone device:device];
    k->_primarySourceMatrixOrigin = _primarySourceMatrixOrigin, k->_secondarySourceMatrixOrigin = _secondarySourceMatrixOrigin, k->_resultMatrixOrigin = _resultMatrixOrigin;
    k->_batchStart = _batchStart, k->_batchSize = _batchSize, k->_shape = _shape;
    return k;
}
@end

/* --- products --- */

@implementation MPSMatrixMultiplication {
    BOOL _transA, _transB;
    NSUInteger _m, _n, _k;
    double _alpha, _beta;
}
@synthesize resultMatrixOrigin = _resultMatrixOrigin, leftMatrixOrigin = _leftMatrixOrigin, rightMatrixOrigin = _rightMatrixOrigin, batchStart = _batchStart, batchSize = _batchSize;
- (instancetype)initWithDevice:(id<MTLDevice>)device transposeLeft:(BOOL)left transposeRight:(BOOL)right resultRows:(NSUInteger)rows resultColumns:(NSUInteger)columns interiorColumns:(NSUInteger)interior
                         alpha:(double)alpha beta:(double)beta
{
    MPSRequire(rows && columns && interior, "the sizes may not be 0");
    if ((self = [super initWithDevice:device])) _transA = left, _transB = right, _m = rows, _n = columns, _k = interior, _alpha = alpha, _beta = beta, _batchSize = NSUIntegerMax;
    return self;
}
- (instancetype)initWithDevice:(id<MTLDevice>)device resultRows:(NSUInteger)rows resultColumns:(NSUInteger)columns interiorColumns:(NSUInteger)interior
{
    return [self initWithDevice:device transposeLeft:NO transposeRight:NO resultRows:rows resultColumns:columns interiorColumns:interior alpha:1 beta:0];
}
#define KEY(name) @"MPSMatrixMultiplication." name
- (instancetype)initWithCoder:(NSCoder *)c device:(id<MTLDevice>)device
{
    if ((self = [super initWithCoder:c device:device])) {
        _transA = [c decodeBoolForKey:KEY("transA")], _transB = [c decodeBoolForKey:KEY("transB")];
        _m = (NSUInteger)[c decodeIntegerForKey:KEY("M")], _n = (NSUInteger)[c decodeIntegerForKey:KEY("N")], _k = (NSUInteger)[c decodeIntegerForKey:KEY("K")];
        _alpha = [c decodeDoubleForKey:KEY("alpha")], _beta = [c decodeDoubleForKey:KEY("beta")];
        _batchStart = (NSUInteger)[c decodeIntegerForKey:KEY("batchStart")], _batchSize = (NSUInteger)[c decodeIntegerForKey:KEY("batchSize")];
        _leftMatrixOrigin = originFrom(c, KEY("leftMatrixOrigin"), nil), _rightMatrixOrigin = originFrom(c, KEY("rightMatrixOrigin"), nil);
        _resultMatrixOrigin = originFrom(c, KEY("resultMatrixOrigin"), KEY("resulttMatrixOrigin.z"));       /* (macOS's spelling) */
    }
    return self;
}
- (void)encodeWithCoder:(NSCoder *)c
{
    [super encodeWithCoder:c];
    [c encodeBool:_transA forKey:KEY("transA")], [c encodeBool:_transB forKey:KEY("transB")];
    [c encodeInteger:(NSInteger)_m forKey:KEY("M")], [c encodeInteger:(NSInteger)_n forKey:KEY("N")], [c encodeInteger:(NSInteger)_k forKey:KEY("K")];
    [c encodeDouble:_alpha forKey:KEY("alpha")], [c encodeDouble:_beta forKey:KEY("beta")];
    [c encodeInteger:(NSInteger)_batchStart forKey:KEY("batchStart")], [c encodeInteger:(NSInteger)_batchSize forKey:KEY("batchSize")];
    originTo(c, KEY("leftMatrixOrigin"), _leftMatrixOrigin, nil), originTo(c, KEY("rightMatrixOrigin"), _rightMatrixOrigin, nil), originTo(c, KEY("resultMatrixOrigin"), _resultMatrixOrigin, KEY("resulttMatrixOrigin.z"));
}
#undef KEY
- (instancetype)copyWithZone:(NSZone *)zone device:(id<MTLDevice>)device
{
    MPSMatrixMultiplication *k = [super copyWithZone:zone device:device];
    k->_transA = _transA, k->_transB = _transB, k->_m = _m, k->_n = _n, k->_k = _k, k->_alpha = _alpha, k->_beta = _beta, k->_batchStart = _batchStart, k->_batchSize = _batchSize;
    k->_leftMatrixOrigin = _leftMatrixOrigin, k->_rightMatrixOrigin = _rightMatrixOrigin, k->_resultMatrixOrigin = _resultMatrixOrigin;
    return k;
}
- (void)encodeToCommandBuffer:(id<MTLCommandBuffer>)buffer leftMatrix:(MPSMatrix *)a rightMatrix:(MPSMatrix *)b resultMatrix:(MPSMatrix *)c
{
    MPSDataType l = a.dataType, r = b.dataType, to = c.dataType;
    MPSRequire(l == r || (l == MPSDataTypeFloat32 && r == MPSDataTypeFloat16 && to == MPSDataTypeFloat32), "of different numbers only 32-bit floats can be multiplied with 16-bit floats, into 32-bit floats");
    MPSRequire(l == MPSDataTypeFloat32 || l == MPSDataTypeFloat16 || l == MPSDataTypeInt16 || l == MPSDataTypeInt8, "these numbers can't be multiplied");
    MPSRequire(to == MPSDataTypeFloat32 || (to == MPSDataTypeFloat16 && l == MPSDataTypeFloat16), "the result of these numbers must be 32-bit floats");
    MPSMatrixWork w = {.inner = (unsigned)_k, .turnA = _transA, .turnB = _transB, .alpha = (float)_alpha, .beta = (float)_beta};
    w.a = grid(a, _leftMatrixOrigin, _batchStart, _transA ? _k : _m, _transA ? _m : _k), w.b = grid(b, _rightMatrixOrigin, _batchStart, _transB ? _n : _k, _transB ? _k : _n);
    w.c = grid(c, _resultMatrixOrigin, _batchStart, _m, _n);
    run(self, buffer, @"product", &w, @[part(a), part(b), part(c)], _n, _m, batch(_batchStart, _batchSize, a.matrices, b.matrices, c.matrices));
    FinchMPSWasRead(a), FinchMPSWasRead(b);
}
@end

@implementation MPSMatrixVectorMultiplication
- (instancetype)initWithDevice:(id<MTLDevice>)device transpose:(BOOL)transpose rows:(NSUInteger)rows columns:(NSUInteger)columns alpha:(double)alpha beta:(double)beta
{
    MPSRequire(rows && columns, "the sizes may not be 0");
    if ((self = [super initWithDevice:device])) _shape = (MPSMade){.rows = rows, .columns = columns, .turned = transpose, .alpha = alpha, .beta = beta};
    return self;
}
- (instancetype)initWithDevice:(id<MTLDevice>)device rows:(NSUInteger)rows columns:(NSUInteger)columns { return [self initWithDevice:device transpose:NO rows:rows columns:columns alpha:1 beta:0]; }
- (void)encodeToCommandBuffer:(id<MTLCommandBuffer>)buffer inputMatrix:(MPSMatrix *)a inputVector:(MPSVector *)x resultVector:(MPSVector *)y
{
    floats(a.dataType), floats(x.dataType), floats(y.dataType);
    NSUInteger m = _shape.rows, n = _shape.columns, start = self.batchStart;
    MPSMatrixWork w = {.inner = (unsigned)n, .turnA = _shape.turned, .alpha = (float)_shape.alpha, .beta = (float)_shape.beta};
    w.a = grid(a, self.primarySourceMatrixOrigin, start, _shape.turned ? n : m, _shape.turned ? m : n), w.b = line(x, self.secondarySourceMatrixOrigin, start, n), w.c = line(y, self.resultMatrixOrigin, start, m);
    run(self, buffer, @"product", &w, @[part(a), part(x), part(y)], 1, m, batch(start, self.batchSize, a.matrices, x.vectors, y.vectors));
    FinchMPSWasRead(a), FinchMPSWasRead(x);
}
@end

/* --- copies --- */

@implementation MPSMatrixCopyDescriptor {
@package
    NSMutableArray *_from, *_to, *_offsets;        /* the offsets as NSData, or a place in a buffer */
    MPSVector *_vector;
}
+ (instancetype)descriptorWithSourceMatrix:(MPSMatrix *)from destinationMatrix:(MPSMatrix *)to offsets:(MPSMatrixCopyOffsets)offsets
{
    MPSMatrixCopyDescriptor *d = [[self alloc] initWithDevice:from.device count:1];
    [d setCopyOperationAtIndex:0 sourceMatrix:from destinationMatrix:to offsets:offsets];
    return d;
}
- (instancetype)initWithDevice:(id<MTLDevice>)device count:(NSUInteger)count
{
    if ((self = [super init])) {
        _from = [NSMutableArray new], _to = [NSMutableArray new], _offsets = [NSMutableArray new];
        for (NSUInteger i = 0; i < count; i++) [_from addObject:NSNull.null], [_to addObject:NSNull.null], [_offsets addObject:NSNull.null];
    }
    return self;
}
- (instancetype)initWithSourceMatrices:(NSArray<MPSMatrix *> *)from destinationMatrices:(NSArray<MPSMatrix *> *)to offsetVector:(MPSVector *)offsets offset:(NSUInteger)byteOffset
{
    MPSRequire(from.count == to.count, "there must be as many destinations (%lu) as sources (%lu)", to.count, from.count);
    MPSRequire(offsets.dataType == MPSDataTypeUInt32 && offsets.length * 4 >= byteOffset + from.count * sizeof(MPSMatrixCopyOffsets), "the vector must have 32-bit integers, four for each copy");
    if ((self = [super init])) {
        _from = [from mutableCopy], _to = [to mutableCopy], _offsets = [NSMutableArray new], _vector = offsets;
        for (NSUInteger i = 0; i < from.count; i++) [_offsets addObject:[FinchMPSPart of:offsets.data at:offsets.offset + byteOffset + i * sizeof(MPSMatrixCopyOffsets)]];
    }
    return self;
}
- (void)setCopyOperationAtIndex:(NSUInteger)i sourceMatrix:(MPSMatrix *)from destinationMatrix:(MPSMatrix *)to offsets:(MPSMatrixCopyOffsets)offsets
{
    MPSRequire(i < _from.count, "there are only %lu copies", _from.count);
    _from[i] = from, _to[i] = to, _offsets[i] = [NSData dataWithBytes:&offsets length:sizeof offsets];
}
@end

@implementation MPSMatrixCopy
@synthesize copyRows = _copyRows, copyColumns = _copyColumns, sourcesAreTransposed = _sourcesAreTransposed, destinationsAreTransposed = _destinationsAreTransposed;
- (instancetype)initWithDevice:(id<MTLDevice>)device copyRows:(NSUInteger)rows copyColumns:(NSUInteger)columns sourcesAreTransposed:(BOOL)from destinationsAreTransposed:(BOOL)to
{
    if ((self = [super initWithDevice:device])) _copyRows = rows, _copyColumns = columns, _sourcesAreTransposed = from, _destinationsAreTransposed = to;
    return self;
}
#define KEY(name) @"MPSMatrixLookUpAndCopy." name
- (instancetype)initWithCoder:(NSCoder *)c device:(id<MTLDevice>)device
{
    if ((self = [super initWithCoder:c device:device])) {
        _copyRows = (NSUInteger)[c decodeIntegerForKey:KEY("copyRows")], _copyColumns = (NSUInteger)[c decodeIntegerForKey:KEY("copyColumns")];
        _sourcesAreTransposed = [c decodeBoolForKey:KEY("transposeSource")], _destinationsAreTransposed = [c decodeBoolForKey:KEY("transposeDestination")];
    }
    return self;
}
- (void)encodeWithCoder:(NSCoder *)c
{
    [super encodeWithCoder:c];
    [c encodeInteger:(NSInteger)_copyRows forKey:KEY("copyRows")], [c encodeInteger:(NSInteger)_copyColumns forKey:KEY("copyColumns")];
    [c encodeBool:_sourcesAreTransposed forKey:KEY("transposeSource")], [c encodeBool:_destinationsAreTransposed forKey:KEY("transposeDestination")];
}
#undef KEY
- (instancetype)copyWithZone:(NSZone *)zone device:(id<MTLDevice>)device
{
    MPSMatrixCopy *k = [super copyWithZone:zone device:device];
    k->_copyRows = _copyRows, k->_copyColumns = _copyColumns, k->_sourcesAreTransposed = _sourcesAreTransposed, k->_destinationsAreTransposed = _destinationsAreTransposed;
    return k;
}
- (void)encodeToCommandBuffer:(id<MTLCommandBuffer>)buffer copyDescriptor:(MPSMatrixCopyDescriptor *)d
{
    [self encodeToCommandBuffer:buffer copyDescriptor:d rowPermuteIndices:nil rowPermuteOffset:0 columnPermuteIndices:nil columnPermuteOffset:0];
}
- (void)encodeToCommandBuffer:(id<MTLCommandBuffer>)buffer copyDescriptor:(MPSMatrixCopyDescriptor *)d rowPermuteIndices:(MPSVector *)rows rowPermuteOffset:(NSUInteger)rowOffset
         columnPermuteIndices:(MPSVector *)columns columnPermuteOffset:(NSUInteger)columnOffset
{
    NSUInteger tall = _destinationsAreTransposed ? _copyColumns : _copyRows, wide = _destinationsAreTransposed ? _copyRows : _copyColumns;
    MPSRequire(!rows || (rows.dataType == MPSDataTypeUInt32 && rowOffset + tall <= rows.length), "rowPermuteIndices must hold a 32-bit integer for each row");
    MPSRequire(!columns || (columns.dataType == MPSDataTypeUInt32 && columnOffset + wide <= columns.length), "columnPermuteIndices must hold a 32-bit integer for each column");
    NSData *none = [NSMutableData dataWithLength:4];
    for (NSUInteger i = 0; i < d->_from.count; i++) {
        MPSMatrix *a = d->_from[i], *b = d->_to[i];
        MPSRequire([a isKindOfClass:MPSMatrix.class] && [b isKindOfClass:MPSMatrix.class], "copy %lu was never set", i);
        MPSRequire(a.dataType == b.dataType, "source and destination must have the same kind of numbers");
        if ([d->_offsets[i] isKindOfClass:NSData.class]) {
            MPSMatrixCopyOffsets o;
            [(NSData *)d->_offsets[i] getBytes:&o length:sizeof o];
            NSUInteger r = o.sourceRowOffset + _copyRows, c = o.sourceColumnOffset + _copyColumns;
            MPSRequire((_sourcesAreTransposed ? c : r) <= a.rows && (_sourcesAreTransposed ? r : c) <= a.columns, "copy %lu reads beyond its source", i);
            r = o.destinationRowOffset + _copyRows, c = o.destinationColumnOffset + _copyColumns;
            MPSRequire(rows || columns || ((_destinationsAreTransposed ? c : r) <= b.rows && (_destinationsAreTransposed ? r : c) <= b.columns), "copy %lu writes beyond its destination", i);
        }
        MTLOrigin zero = {0, 0, 0};
        MPSMatrixWork w = {.turnA = _sourcesAreTransposed, .turnB = _destinationsAreTransposed, .op = (rows ? 1 : 0) | (columns ? 2 : 0), .size = (unsigned)MPSSizeofMPSDataType(a.dataType)};
        w.a = grid(a, zero, 0, 0, 0), w.b = grid(b, zero, 0, 0, 0);
        run(self, buffer, @"copied", &w,
            @[part(a), part(b), d->_offsets[i], rows ? [FinchMPSPart of:rows.data at:rows.offset + rowOffset * 4] : none, columns ? [FinchMPSPart of:columns.data at:columns.offset + columnOffset * 4] : none],
            _copyColumns, _copyRows, MIN(a.matrices, b.matrices));
        FinchMPSWasRead(a);
    }
    if (rows) FinchMPSWasRead(rows);
    if (columns) FinchMPSWasRead(columns);
    if (d->_vector) FinchMPSWasRead(d->_vector);
}
@end

/* --- decompositions --- */

@implementation MPSMatrixDecompositionLU
- (instancetype)initWithDevice:(id<MTLDevice>)device rows:(NSUInteger)rows columns:(NSUInteger)columns
{
    MPSRequire(rows && columns, "the sizes may not be 0");
    if ((self = [super initWithDevice:device])) _shape = (MPSMade){.rows = rows, .columns = columns};
    return self;
}
- (void)encodeToCommandBuffer:(id<MTLCommandBuffer>)buffer sourceMatrix:(MPSMatrix *)a resultMatrix:(MPSMatrix *)b pivotIndices:(MPSMatrix *)p status:(id<MTLBuffer>)status
{
    floats(a.dataType), floats(b.dataType);
    MPSRequire(p.dataType == MPSDataTypeUInt32, "pivotIndices must have 32-bit integers");
    NSUInteger m = _shape.rows, n = _shape.columns, start = self.batchStart;
    MTLOrigin zero = {0, 0, 0};
    MPSMatrixWork w = {.a = grid(b, self.resultMatrixOrigin, start, m, n), .b = grid(p, zero, start, 1, MIN(m, n)), .rows = (unsigned)m, .columns = (unsigned)n};
    w.matrices = batch(start, self.batchSize, a.matrices, b.matrices, p.matrices);
    take(self, buffer, a, b, grid(a, self.sourceMatrixOrigin, start, m, n), w.a, m, n, w.matrices);
    run(self, buffer, @"lu", &w, @[part(b), part(p), status ?: spare(buffer)], 1, 1, 1);
    FinchMPSWasRead(a);
}
@end

@implementation MPSMatrixDecompositionCholesky
- (instancetype)initWithDevice:(id<MTLDevice>)device lower:(BOOL)lower order:(NSUInteger)order
{
    MPSRequire(order, "the order may not be 0");
    if ((self = [super initWithDevice:device])) _shape = (MPSMade){.rows = order, .columns = order, .lower = lower};
    return self;
}
- (void)encodeToCommandBuffer:(id<MTLCommandBuffer>)buffer sourceMatrix:(MPSMatrix *)a resultMatrix:(MPSMatrix *)b status:(id<MTLBuffer>)status
{
    floats(a.dataType), floats(b.dataType);
    NSUInteger n = _shape.rows, start = self.batchStart;
    MPSMatrixWork w = {.a = grid(b, self.resultMatrixOrigin, start, n, n), .rows = (unsigned)n, .lower = _shape.lower, .matrices = batch(start, self.batchSize, a.matrices, b.matrices, b.matrices)};
    take(self, buffer, a, b, grid(a, self.sourceMatrixOrigin, start, n, n), w.a, n, n, w.matrices);
    run(self, buffer, @"cholesky", &w, @[part(b), status ?: spare(buffer)], 1, 1, 1);
    FinchMPSWasRead(a);
}
@end

/* --- solutions --- */

/* One triangle's part of a solution: op(a) * x = alpha * b, or x * op(a) = alpha * b. */
static void
solve(MPSMatrixBinaryKernel *k, MPSMade s, id<MTLCommandBuffer> buffer, MPSMatrix *a, MPSMatrix *b, MTLOrigin from, MPSMatrix *x)
{
    NSUInteger start = k.batchStart, rows = s.right ? s.sides : s.rows, columns = s.right ? s.rows : s.sides;
    MPSMatrixWork w = {.inner = (unsigned)s.rows, .turnA = s.turned, .lower = s.lower, .unit = s.unit, .right = s.right, .alpha = (float)s.alpha};
    w.a = grid(a, k.primarySourceMatrixOrigin, start, s.rows, s.rows), w.b = grid(b, from, start, rows, columns), w.c = grid(x, k.resultMatrixOrigin, start, rows, columns);
    run(k, buffer, @"solved", &w, @[part(a), part(b), part(x)], s.sides, batch(start, k.batchSize, a.matrices, b.matrices, x.matrices), 1);
}

@implementation MPSMatrixSolveTriangular
- (instancetype)initWithDevice:(id<MTLDevice>)device right:(BOOL)right upper:(BOOL)upper transpose:(BOOL)transpose unit:(BOOL)unit order:(NSUInteger)order numberOfRightHandSides:(NSUInteger)sides
                         alpha:(double)alpha
{
    MPSRequire(order && sides, "the sizes may not be 0");
    if ((self = [super initWithDevice:device])) _shape = (MPSMade){.rows = order, .sides = sides, .lower = !upper, .turned = transpose, .right = right, .unit = unit, .alpha = alpha};
    return self;
}
- (void)encodeToCommandBuffer:(id<MTLCommandBuffer>)buffer sourceMatrix:(MPSMatrix *)a rightHandSideMatrix:(MPSMatrix *)b solutionMatrix:(MPSMatrix *)x
{
    floats(a.dataType), floats(b.dataType), floats(x.dataType);
    solve(self, _shape, buffer, a, b, self.secondarySourceMatrixOrigin, x);
    FinchMPSWasRead(a), FinchMPSWasRead(b);
}
@end

@implementation MPSMatrixSolveLU
- (instancetype)initWithDevice:(id<MTLDevice>)device transpose:(BOOL)transpose order:(NSUInteger)order numberOfRightHandSides:(NSUInteger)sides
{
    MPSRequire(order && sides, "the sizes may not be 0");
    if ((self = [super initWithDevice:device])) _shape = (MPSMade){.rows = order, .sides = sides, .turned = transpose, .alpha = 1};
    return self;
}
- (void)encodeToCommandBuffer:(id<MTLCommandBuffer>)buffer sourceMatrix:(MPSMatrix *)a rightHandSideMatrix:(MPSMatrix *)b pivotIndices:(MPSMatrix *)p solutionMatrix:(MPSMatrix *)x
{
    floats(a.dataType), floats(b.dataType), floats(x.dataType);
    MPSRequire(p.dataType == MPSDataTypeUInt32, "pivotIndices must have 32-bit integers");
    NSUInteger n = _shape.rows, start = self.batchStart;
    MTLOrigin zero = {0, 0, 0}, to = self.resultMatrixOrigin;
    unsigned matrices = batch(start, self.batchSize, MIN(a.matrices, p.matrices), b.matrices, x.matrices);
    MPSMatrixWork swap = {.a = grid(p, zero, start, 1, n), .c = grid(x, to, start, n, _shape.sides), .inner = (unsigned)n, .op = _shape.turned};
    MPSMade l = _shape, u = _shape;
    l.lower = YES, l.unit = YES;
    if (_shape.turned) {
        /* The other way round: a = P' L U, and turned U' L' P. */
        solve(self, u, buffer, a, b, self.secondarySourceMatrixOrigin, x), solve(self, l, buffer, a, x, to, x);
        run(self, buffer, @"swapped", &swap, @[part(p), part(x)], _shape.sides, matrices, 1);
    } else {
        take(self, buffer, b, x, grid(b, self.secondarySourceMatrixOrigin, start, n, _shape.sides), swap.c, n, _shape.sides, matrices);
        run(self, buffer, @"swapped", &swap, @[part(p), part(x)], _shape.sides, matrices, 1);
        solve(self, l, buffer, a, x, to, x), solve(self, u, buffer, a, x, to, x);
    }
    FinchMPSWasRead(a), FinchMPSWasRead(b), FinchMPSWasRead(p);
}
@end

@implementation MPSMatrixSolveCholesky
- (instancetype)initWithDevice:(id<MTLDevice>)device upper:(BOOL)upper order:(NSUInteger)order numberOfRightHandSides:(NSUInteger)sides
{
    MPSRequire(order && sides, "the sizes may not be 0");
    if ((self = [super initWithDevice:device])) _shape = (MPSMade){.rows = order, .sides = sides, .lower = !upper, .alpha = 1};
    return self;
}
- (void)encodeToCommandBuffer:(id<MTLCommandBuffer>)buffer sourceMatrix:(MPSMatrix *)a rightHandSideMatrix:(MPSMatrix *)b solutionMatrix:(MPSMatrix *)x
{
    floats(a.dataType), floats(b.dataType), floats(x.dataType);
    /* a = L L', or U' U: first the one that begins at the top. */
    MPSMade first = _shape, second = _shape;
    first.turned = !_shape.lower, second.turned = _shape.lower;
    solve(self, first, buffer, a, b, self.secondarySourceMatrixOrigin, x), solve(self, second, buffer, a, x, self.resultMatrixOrigin, x);
    FinchMPSWasRead(a), FinchMPSWasRead(b);
}
@end

/* --- softmax and the largest values: as many rows and columns as asked for, or as there are --- */

#define SOURCE_SIZE(Name)                                                                                                                                      \
    -(instancetype)initWithCoder : (NSCoder *)c device : (id<MTLDevice>)device                                                                                 \
    {                                                                                                                                                          \
        if ((self = [super initWithCoder:c device:device]))                                                                                                    \
            _sourceRows = (NSUInteger)[c decodeIntegerForKey:@Name "._sourceRows"], _sourceColumns = (NSUInteger)[c decodeIntegerForKey:@Name "._sourceColumns;"]; \
        return self;                                                                                                                                           \
    }                                                                                                                                                          \
    -(void)encodeWithCoder : (NSCoder *)c                                                                                                                      \
    {                                                                                                                                                          \
        [super encodeWithCoder:c];                                                                                                                             \
        [c encodeInteger:(NSInteger)_sourceRows forKey:@Name "._sourceRows"], [c encodeInteger:(NSInteger)_sourceColumns forKey:@Name "._sourceColumns;"];     \
    }

@implementation MPSMatrixSoftMax
@synthesize sourceRows = _sourceRows, sourceColumns = _sourceColumns;
- (instancetype)initWithDevice:(id<MTLDevice>)device
{
    if ((self = [super initWithDevice:device])) _sourceRows = _sourceColumns = NSUIntegerMax;
    return self;
}
SOURCE_SIZE("MPMatrixSoftMax")
- (instancetype)copyWithZone:(NSZone *)zone device:(id<MTLDevice>)device
{
    MPSMatrixSoftMax *k = [super copyWithZone:zone device:device];
    k->_sourceRows = _sourceRows, k->_sourceColumns = _sourceColumns;
    return k;
}
- (BOOL)logarithm { return NO; }
- (void)encodeToCommandBuffer:(id<MTLCommandBuffer>)buffer inputMatrix:(MPSMatrix *)a resultMatrix:(MPSMatrix *)b
{
    floats(a.dataType);
    MPSRequire(a.dataType == b.dataType, "source and result must have the same kind of numbers");
    MTLOrigin from = self.sourceMatrixOrigin;
    MPSRequire(from.x < a.rows && from.y < a.columns, "the origin is outside of the source");
    NSUInteger m = MIN(_sourceRows, a.rows - from.x), n = MIN(_sourceColumns, a.columns - from.y), start = self.batchStart;
    MPSMatrixWork w = {.a = grid(a, from, start, m, n), .b = grid(b, self.resultMatrixOrigin, start, m, n), .columns = (unsigned)n, .op = self.logarithm};
    run(self, buffer, @"softmax", &w, @[part(a), part(b)], m, batch(start, self.batchSize, a.matrices, b.matrices, b.matrices), 1);
    FinchMPSWasRead(a);
}
@end
@implementation MPSMatrixLogSoftMax
- (BOOL)logarithm { return YES; }
@end

@implementation MPSMatrixSoftMaxGradient
@synthesize sourceRows = _sourceRows, sourceColumns = _sourceColumns;
- (instancetype)initWithDevice:(id<MTLDevice>)device
{
    if ((self = [super initWithDevice:device])) _sourceRows = _sourceColumns = NSUIntegerMax;
    return self;
}
SOURCE_SIZE("MPMatrixSoftMaxGradient")
- (instancetype)copyWithZone:(NSZone *)zone device:(id<MTLDevice>)device
{
    MPSMatrixSoftMaxGradient *k = [super copyWithZone:zone device:device];
    k->_sourceRows = _sourceRows, k->_sourceColumns = _sourceColumns;
    return k;
}
- (BOOL)logarithm { return NO; }
- (void)encodeToCommandBuffer:(id<MTLCommandBuffer>)buffer gradientMatrix:(MPSMatrix *)g forwardOutputMatrix:(MPSMatrix *)y resultMatrix:(MPSMatrix *)x
{
    floats(g.dataType), floats(y.dataType), floats(x.dataType);
    MTLOrigin a = self.primarySourceMatrixOrigin, b = self.secondarySourceMatrixOrigin;
    MPSRequire(a.x < g.rows && a.y < g.columns && b.x < y.rows && b.y < y.columns, "an origin is outside of its source");
    NSUInteger m = MIN(_sourceRows, MIN(g.rows - a.x, y.rows - b.x)), n = MIN(_sourceColumns, MIN(g.columns - a.y, y.columns - b.y)), start = self.batchStart;
    MPSMatrixWork w = {.a = grid(g, a, start, m, n), .b = grid(y, b, start, m, n), .c = grid(x, self.resultMatrixOrigin, start, m, n), .columns = (unsigned)n, .op = self.logarithm};
    run(self, buffer, @"softmaxGradient", &w, @[part(g), part(y), part(x)], m, batch(start, self.batchSize, g.matrices, y.matrices, x.matrices), 1);
    FinchMPSWasRead(g), FinchMPSWasRead(y);
}
@end
@implementation MPSMatrixLogSoftMaxGradient
- (BOOL)logarithm { return YES; }
@end

@implementation MPSMatrixFindTopK
@synthesize sourceRows = _sourceRows, sourceColumns = _sourceColumns, indexOffset = _indexOffset, numberOfTopKValues = _numberOfTopKValues;
- (instancetype)initWithDevice:(id<MTLDevice>)device numberOfTopKValues:(NSUInteger)n
{
    if ((self = [super initWithDevice:device])) _sourceRows = _sourceColumns = NSUIntegerMax, _numberOfTopKValues = n;
    return self;
}
- (instancetype)initWithCoder:(NSCoder *)c device:(id<MTLDevice>)device
{
    if ((self = [super initWithCoder:c device:device])) {
        _sourceRows = (NSUInteger)[c decodeIntegerForKey:@"MPMatrixFindTopK._sourceRows"], _sourceColumns = (NSUInteger)[c decodeIntegerForKey:@"MPMatrixFindTopK._sourceColumns;"];
        _indexOffset = (NSUInteger)[c decodeIntegerForKey:@"MPMatrixFindTopK._indexOffset"], _numberOfTopKValues = (NSUInteger)[c decodeIntegerForKey:@"MPMatrixFindTopK._numberOfTopKValues;"];
    }
    return self;
}
- (void)encodeWithCoder:(NSCoder *)c
{
    [super encodeWithCoder:c];
    [c encodeInteger:(NSInteger)_sourceRows forKey:@"MPMatrixFindTopK._sourceRows"], [c encodeInteger:(NSInteger)_sourceColumns forKey:@"MPMatrixFindTopK._sourceColumns;"];
    [c encodeInteger:(NSInteger)_indexOffset forKey:@"MPMatrixFindTopK._indexOffset"], [c encodeInteger:(NSInteger)_numberOfTopKValues forKey:@"MPMatrixFindTopK._numberOfTopKValues;"];
    [c encodeBool:NO forKey:@"MPSMatrixFindTopK._alongColumns"];
}
- (instancetype)copyWithZone:(NSZone *)zone device:(id<MTLDevice>)device
{
    MPSMatrixFindTopK *k = [super copyWithZone:zone device:device];
    k->_sourceRows = _sourceRows, k->_sourceColumns = _sourceColumns, k->_indexOffset = _indexOffset, k->_numberOfTopKValues = _numberOfTopKValues;
    return k;
}
- (void)encodeToCommandBuffer:(id<MTLCommandBuffer>)buffer inputMatrix:(MPSMatrix *)a resultIndexMatrix:(MPSMatrix *)places resultValueMatrix:(MPSMatrix *)values
{
    floats(a.dataType);
    MPSRequire(a.dataType == values.dataType, "the values must be the source's kind of numbers");
    MPSRequire(places.dataType == MPSDataTypeUInt32, "resultIndexMatrix must have 32-bit integers");
    MPSRequire(_numberOfTopKValues && _numberOfTopKValues <= 16, "numberOfTopKValues (%lu) must be from 1 to 16", _numberOfTopKValues);
    MTLOrigin from = self.sourceMatrixOrigin, to = self.resultMatrixOrigin;
    MPSRequire(from.x < a.rows && from.y < a.columns, "the origin is outside of the source");
    NSUInteger m = MIN(_sourceRows, a.rows - from.x), n = MIN(_sourceColumns, a.columns - from.y), start = self.batchStart;
    MPSRequire(n >= _numberOfTopKValues, "there are only %lu columns for %lu values", n, _numberOfTopKValues);
    MPSMatrixWork w = {.a = grid(a, from, start, m, n), .b = grid(places, to, start, m, _numberOfTopKValues), .c = grid(values, to, start, m, _numberOfTopKValues), .columns = (unsigned)n,
        .inner = (unsigned)_numberOfTopKValues, .op = (unsigned)_indexOffset};
    run(self, buffer, @"largest", &w, @[part(a), part(places), part(values)], m, batch(start, self.batchSize, a.matrices, places.matrices, values.matrices), 1);
    FinchMPSWasRead(a);
}
@end
