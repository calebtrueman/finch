// SPDX-License-Identifier: MIT OR Apache-2.0
#import "CoreMLInternal.h"
#import <IOSurface/IOSurface.h>

size_t FCMSizeOf(MLMultiArrayDataType type) {
    switch (type) {
    case MLMultiArrayDataTypeDouble: return 8;
    case MLMultiArrayDataTypeFloat32: case MLMultiArrayDataTypeInt32: return 4;
    case MLMultiArrayDataTypeFloat16: return 2;
    case MLMultiArrayDataTypeInt8: return 1;
    }
    return 0;
}
NSString *FCMDataTypeName(MLMultiArrayDataType type) {
    switch (type) {
    case MLMultiArrayDataTypeDouble: return @"Double";
    case MLMultiArrayDataTypeFloat32: return @"Float32";
    case MLMultiArrayDataTypeFloat16: return @"Float16";
    case MLMultiArrayDataTypeInt32: return @"Int32";
    case MLMultiArrayDataTypeInt8: return @"Int8";
    }
    return @"MLMultiArrayDataTypeInvalid";
}

static NSNumber *load(const void *p, MLMultiArrayDataType type) {
    switch (type) {
    case MLMultiArrayDataTypeDouble: { double v; memcpy(&v, p, 8); return @(v); }
    case MLMultiArrayDataTypeFloat32: { float v; memcpy(&v, p, 4); return @(v); }
    case MLMultiArrayDataTypeFloat16: { _Float16 v; memcpy(&v, p, 2); return @((float)v); }
    case MLMultiArrayDataTypeInt32: { int32_t v; memcpy(&v, p, 4); return @(v); }
    case MLMultiArrayDataTypeInt8: return @(*(const int8_t *)p);
    }
    return nil;
}
// NSNumber's own conversion: a floating number saturates, an integer is truncated
static int32_t integerOf(NSNumber *n) {
    char type = n.objCType[0];
    double v = n.doubleValue;
    if (type != 'f' && type != 'd') return (int32_t)n.longLongValue;
    return v != v ? 0 : v <= INT32_MIN ? INT32_MIN : v >= INT32_MAX ? INT32_MAX : (int32_t)v;
}
static void store(NSNumber *number, void *p, MLMultiArrayDataType type) {
    switch (type) {
    case MLMultiArrayDataTypeDouble: { double v = number.doubleValue; memcpy(p, &v, 8); break; }
    case MLMultiArrayDataTypeFloat32: { float v = number.floatValue; memcpy(p, &v, 4); break; }
    case MLMultiArrayDataTypeFloat16: { _Float16 v = (_Float16)number.floatValue; memcpy(p, &v, 2); break; }
    case MLMultiArrayDataTypeInt32: { int32_t v = integerOf(number); memcpy(p, &v, 4); break; }
    case MLMultiArrayDataTypeInt8: *(int8_t *)p = (int8_t)integerOf(number); break;
    }
}
// As a number and back, for changes of type
static double value(const void *p, MLMultiArrayDataType type) {
    switch (type) {
    case MLMultiArrayDataTypeDouble: { double v; memcpy(&v, p, 8); return v; }
    case MLMultiArrayDataTypeFloat32: { float v; memcpy(&v, p, 4); return v; }
    case MLMultiArrayDataTypeFloat16: { _Float16 v; memcpy(&v, p, 2); return v; }
    case MLMultiArrayDataTypeInt32: { int32_t v; memcpy(&v, p, 4); return v; }
    case MLMultiArrayDataTypeInt8: return *(const int8_t *)p;
    }
    return 0;
}
static int32_t integer(double v) { return v != v ? 0 : v <= INT32_MIN ? INT32_MIN : v >= INT32_MAX ? INT32_MAX : (int32_t)v; }
static void put(double v, void *p, MLMultiArrayDataType type) {
    switch (type) {
    case MLMultiArrayDataTypeDouble: memcpy(p, &v, 8); break;
    case MLMultiArrayDataTypeFloat32: { float f = (float)v; memcpy(p, &f, 4); break; }
    case MLMultiArrayDataTypeFloat16: { _Float16 f = (_Float16)v; memcpy(p, &f, 2); break; }
    case MLMultiArrayDataTypeInt32: { int32_t i = integer(v); memcpy(p, &i, 4); break; }
    case MLMultiArrayDataTypeInt8: *(int8_t *)p = (int8_t)integer(v); break;
    }
}

@implementation MLMultiArray {
    void *_data;
    void (^_deallocator)(void *);
    BOOL _owned, _locked, _contiguous;
    NSInteger _rank;
    int64_t *_sizes, *_steps;      // _rank of each
    int64_t _reach;                // elements from the first to the last one, or count when there are none
}
@synthesize shape = _shape, strides = _strides, count = _count, dataType = _dataType, pixelBuffer = _pixelBuffer;

// The reason why the shape can't be used, or nil
- (NSString *)fcm_setShape:(NSArray<NSNumber *> *)shape strides:(NSArray<NSNumber *> *)strides type:(MLMultiArrayDataType)type {
    _dataType = type;
    _shape = [shape copy] ?: @[];
    _rank = (NSInteger)_shape.count;
    if (strides && (NSInteger)strides.count != _rank) return [NSString stringWithFormat:@"strides must be %ld elements for shape", (long)_rank];
    _sizes = calloc((size_t)_rank * 2 + 1, sizeof *_sizes);
    _steps = _sizes + _rank;
    NSString *overflow = @"integer overflow in multiplication.";
    int64_t count = 1, step = 1, reach = 0, bytes;
    for (NSInteger i = _rank - 1; i >= 0; i--) {
        int64_t n = _shape[(NSUInteger)i].longLongValue, s = strides ? strides[(NSUInteger)i].longLongValue : step, last;
        if (n < 0 || s < 0 || __builtin_mul_overflow(count, n, &count) || __builtin_mul_overflow(step, n, &step)) return overflow;
        if (n && (__builtin_mul_overflow(n - 1, s, &last) || __builtin_add_overflow(reach, last, &reach))) return overflow;
        _sizes[i] = n;
        _steps[i] = s;
    }
    _count = count;
    // What the memory has to hold: with strides, the first dimension's whole extent
    _reach = count ? reach + 1 : 0;
    if (strides && _rank && count) {
        int64_t whole;
        if (__builtin_mul_overflow(_sizes[0], _steps[0], &whole)) return overflow;
        _reach = MAX(_reach, whole);
    }
    if (__builtin_mul_overflow(_reach, (int64_t)FCMSizeOf(type), &bytes) || bytes > (int64_t)1 << 47) return overflow;
    int64_t natural = 1;
    _contiguous = YES;
    for (NSInteger i = _rank - 1; i >= 0; i--) {
        if (_sizes[i] != 1 && _steps[i] != natural) _contiguous = NO;
        natural *= _sizes[i];
    }
    if (strides) _strides = [strides copy];
    else {
        NSMutableArray *a = [NSMutableArray arrayWithCapacity:(NSUInteger)_rank];
        for (NSInteger i = 0; i < _rank; i++) [a addObject:@(_steps[i])];
        _strides = [a copy];
    }
    return nil;
}

- (instancetype)init {
    return [self initWithShape:@[] dataType:MLMultiArrayDataTypeDouble error:NULL];
}

- (instancetype)initWithShape:(NSArray<NSNumber *> *)shape dataType:(MLMultiArrayDataType)dataType error:(NSError **)error {
    if (!(self = [super init])) return nil;
    NSString *reason = FCMSizeOf(dataType) ? [self fcm_setShape:shape strides:nil type:dataType] : @"unsupported data type.";
    if (!reason) {
        _owned = YES;
        _data = calloc(MAX((size_t)_reach, 1), FCMSizeOf(dataType));
        if (!_data) reason = @"out of memory.";
    }
    if (reason) return FCMFail(error, MLModelErrorGeneric, @"Failed to initialize MLMultiArray with shape, dataType, and storage order. "
                                                            "(Underlying exception: %@)", reason);
    return self;
}

- (instancetype)initWithShape:(NSArray<NSNumber *> *)shape dataType:(MLMultiArrayDataType)dataType strides:(NSArray<NSNumber *> *)strides {
    if (!(self = [super init])) return nil;
    NSString *reason = FCMSizeOf(dataType) ? [self fcm_setShape:shape strides:strides type:dataType] : @"unsupported data type";
    if (!reason) {
        _owned = YES;
        _data = calloc(MAX((size_t)_reach, 1), FCMSizeOf(dataType));
        if (!_data) reason = @"out of memory";
    }
    if (reason) [NSException raise:NSInvalidArgumentException format:@"Failed to allocate MLMultiArray with shape [%@], dataType %@, and strides [%@] due to an error: %@.",
                 [shape componentsJoinedByString:@","], FCMDataTypeName(dataType), [strides componentsJoinedByString:@","], reason];
    return self;
}

- (instancetype)initWithDataPointer:(void *)dataPointer shape:(NSArray<NSNumber *> *)shape dataType:(MLMultiArrayDataType)dataType
                            strides:(NSArray<NSNumber *> *)strides deallocator:(void (^)(void *))deallocator error:(NSError **)error {
    if (!(self = [super init])) return nil;
    NSString *reason = FCMSizeOf(dataType) ? [self fcm_setShape:shape strides:strides type:dataType] : @"unsupported data type";
    if (reason) return FCMFail(error, MLModelErrorGeneric, @"Failed to initialize MLMultiArray using existing buffer. (Underlying exception: %@)", reason);
    _data = dataPointer;
    _deallocator = [deallocator copy];
    return self;
}

- (instancetype)initWithPixelBuffer:(CVPixelBufferRef)pixelBuffer shape:(NSArray<NSNumber *> *)shape {
    if (!(self = [super init])) return nil;
    OSType format = pixelBuffer ? CVPixelBufferGetPixelFormatType(pixelBuffer) : 0;
    if (format != kCVPixelFormatType_OneComponent16Half && format != kCVPixelFormatType_OneComponent8) {
        char name[5] = {(char)(format >> 24), (char)(format >> 16), (char)(format >> 8), (char)format, 0};
        for (int i = 0; i < 4; i++) if (name[i] < 32 || name[i] > 126) name[i] = '?';
        [NSException raise:NSInvalidArgumentException format:@"The pixel format type must be kCVPixelFormatType_OneComponent16Half or "
                                                              "kCVPixelFormatType_OneComponent8. (%s is specified.)", name];
    }
    if (!CVPixelBufferGetIOSurface(pixelBuffer)) [NSException raise:NSInvalidArgumentException format:@"The pixel buffer must use IOSurface."];
    MLMultiArrayDataType type = format == kCVPixelFormatType_OneComponent8 ? MLMultiArrayDataTypeInt8 : MLMultiArrayDataTypeFloat16;
    // The last dimension is a row's; the others are packed one row after the other
    int64_t wide = (int64_t)CVPixelBufferGetWidth(pixelBuffer), high = (int64_t)CVPixelBufferGetHeight(pixelBuffer);
    int64_t step = (int64_t)(CVPixelBufferGetBytesPerRow(pixelBuffer) / FCMSizeOf(type)), rows = 1;
    NSMutableArray *strides = [NSMutableArray new];
    BOOL fits = shape.count && shape.lastObject.longLongValue == wide;
    for (NSUInteger i = shape.count; i-- > 0;) {
        [strides insertObject:i + 1 == shape.count ? @1 : @(step) atIndex:0];
        int64_t n = shape[i].longLongValue;
        if (i + 1 == shape.count) continue;
        if (n < 0 || __builtin_mul_overflow(step, n, &step) || __builtin_mul_overflow(rows, n, &rows)) fits = NO;
        if (!fits) break;
    }
    if (!fits || rows != high || [self fcm_setShape:shape strides:strides type:type])
        [NSException raise:NSInvalidArgumentException
                    format:rows != high ? @"The product of dimensions in the shape ([%@]) except last one must match the pixel buffer's height (%lld)"
                                        : @"The last dimension of the shape ([%@]) must match the pixel buffer's width (%lld)",
                           [shape componentsJoinedByString:@","], rows != high ? high : wide];
    _pixelBuffer = CVPixelBufferRetain(pixelBuffer);
    return self;
}

- (void)dealloc {
    if (_locked) CVPixelBufferUnlockBaseAddress(_pixelBuffer, 0);
    CVPixelBufferRelease(_pixelBuffer);
    if (_owned) free(_data);
    if (_deallocator) _deallocator(_data);
    free(_sizes);
}

- (void)fcm_use:(void (NS_NOESCAPE ^)(char *base))body {
    if (!_pixelBuffer) return body(_data);
    CVPixelBufferLockBaseAddress(_pixelBuffer, 0);
    body(CVPixelBufferGetBaseAddress(_pixelBuffer));
    CVPixelBufferUnlockBaseAddress(_pixelBuffer, 0);
}
- (void *)dataPointer {
    if (!_pixelBuffer) return _data;
    // The pointer has no end of use but the array's own
    @synchronized(self) {
        if (!_locked) _locked = CVPixelBufferLockBaseAddress(_pixelBuffer, 0) == kCVReturnSuccess;
    }
    return CVPixelBufferGetBaseAddress(_pixelBuffer);
}
- (void)getBytesWithHandler:(void (NS_NOESCAPE ^)(const void *, NSInteger))handler {
    [self fcm_use:^(char *base) { handler(base, (NSInteger)((size_t)self->_reach * FCMSizeOf(self->_dataType))); }];
}
- (void)getMutableBytesWithHandler:(void (NS_NOESCAPE ^)(void *, NSInteger, NSArray<NSNumber *> *))handler {
    [self fcm_use:^(char *base) { handler(base, (NSInteger)((size_t)self->_reach * FCMSizeOf(self->_dataType)), self->_strides); }];
}

- (NSInteger)fcm_rank { return _rank; }
- (const int64_t *)fcm_shape { return _sizes; }
- (const int64_t *)fcm_strides { return _steps; }
- (BOOL)fcm_contiguous { return _contiguous; }

// Runs body for each row (the last dimension) in order
- (void)fcm_rows:(void (NS_NOESCAPE ^)(char *row, int64_t n, int64_t step))body {
    if (!_count) return;
    size_t size = FCMSizeOf(_dataType);
    [self fcm_use:^(char *base) {
        if (self->_contiguous) return body(base, self->_count, 1);
        int64_t n = self->_sizes[self->_rank - 1], step = self->_steps[self->_rank - 1];
        for (int64_t row = 0; row < self->_count / n; row++) {
            int64_t left = row, at = 0;
            for (NSInteger i = self->_rank - 2; i >= 0; i--) {
                at += left % self->_sizes[i] * self->_steps[i];
                left /= self->_sizes[i];
            }
            body(base + (size_t)at * size, n, step);
        }
    }];
}
- (void)fcm_copyTo:(void *)buffer {
    __block char *to = buffer;
    size_t size = FCMSizeOf(_dataType);
    [self fcm_rows:^(char *row, int64_t n, int64_t step) {
        if (step == 1) memcpy(to, row, (size_t)n * size);
        else for (int64_t i = 0; i < n; i++) memcpy(to + (size_t)i * size, row + (size_t)(i * step) * size, size);
        to += (size_t)n * size;
    }];
}
- (void)fcm_copyFrom:(const void *)buffer {
    __block const char *from = buffer;
    size_t size = FCMSizeOf(_dataType);
    [self fcm_rows:^(char *row, int64_t n, int64_t step) {
        if (step == 1) memcpy(row, from, (size_t)n * size);
        else for (int64_t i = 0; i < n; i++) memcpy(row + (size_t)(i * step) * size, from + (size_t)i * size, size);
        from += (size_t)n * size;
    }];
}

// Where the element is, in elements, or -1
- (int64_t)fcm_offsetOfIndex:(NSInteger)index {
    if (index < 0) index += _count;
    if (index < 0 || index >= _count) return -1;
    if (_contiguous) return index;
    int64_t at = 0, left = index;
    for (NSInteger i = _rank - 1; i >= 0; i--) {
        at += left % _sizes[i] * _steps[i];
        left /= _sizes[i];
    }
    return at < _reach ? at : -1;
}
- (int64_t)fcm_offsetOfKey:(NSArray<NSNumber *> *)key {
    int64_t at = 0, step;
    for (NSInteger i = 0; i < _rank; i++) if (__builtin_mul_overflow(key[(NSUInteger)i].longLongValue, _steps[i], &step) || __builtin_add_overflow(at, step, &at)) return INT64_MAX;
    return at;
}
- (NSNumber *)fcm_get:(int64_t)at named:(int64_t)name {
    if (at < 0 || at >= _reach) [NSException raise:NSInvalidArgumentException format:@"Could not fetch NSNumber at offset %lld because it is beyond the end of the multi array.", name];
    __block NSNumber *n;
    [self fcm_use:^(char *base) { n = load(base + (size_t)at * FCMSizeOf(self->_dataType), self->_dataType); }];
    return n;
}
- (void)fcm_set:(NSNumber *)number at:(int64_t)at named:(int64_t)name {
    if (at < 0 || at >= _reach) [NSException raise:NSInvalidArgumentException format:@"Could not store NSNumber at offset %lld because it is beyond the end of the multi array.", name];
    [self fcm_use:^(char *base) { store(number, base + (size_t)at * FCMSizeOf(self->_dataType), self->_dataType); }];
}
- (NSNumber *)objectAtIndexedSubscript:(NSInteger)idx { return [self fcm_get:[self fcm_offsetOfIndex:idx] named:idx]; }
- (void)setObject:(NSNumber *)obj atIndexedSubscript:(NSInteger)idx { [self fcm_set:obj at:[self fcm_offsetOfIndex:idx] named:idx]; }
- (NSNumber *)objectForKeyedSubscript:(NSArray<NSNumber *> *)key {
    if ((NSInteger)key.count != _rank) return nil;
    int64_t at = [self fcm_offsetOfKey:key];
    return [self fcm_get:at named:at];
}
- (void)setObject:(NSNumber *)obj forKeyedSubscript:(NSArray<NSNumber *> *)key {
    if ((NSInteger)key.count != _rank) return;
    int64_t at = [self fcm_offsetOfKey:key];
    [self fcm_set:obj at:at named:at];
}

- (void)transferToMultiArray:(MLMultiArray *)destination {
    if (destination.count != _count) [NSException raise:NSInvalidArgumentException format:@"The destination multi array has %ld elements instead of %ld.",
                                      (long)destination.count, (long)_count];
    size_t from = FCMSizeOf(_dataType), to = FCMSizeOf(destination.dataType);
    char *a = malloc(MAX((size_t)_count, 1) * from), *b = a;
    [self fcm_copyTo:a];
    if (destination.dataType != _dataType) {
        b = malloc(MAX((size_t)_count, 1) * to);
        for (NSInteger i = 0; i < _count; i++) put(value(a + (size_t)i * from, _dataType), b + (size_t)i * to, destination.dataType);
    }
    [destination fcm_copyFrom:b];
    if (b != a) free(b);
    free(a);
}

+ (instancetype)multiArrayByConcatenatingMultiArrays:(NSArray<MLMultiArray *> *)multiArrays alongAxis:(NSInteger)axis dataType:(MLMultiArrayDataType)dataType {
    if (!multiArrays.count) [NSException raise:NSInvalidArgumentException format:@"multiArrays shall not be empty."];
    MLMultiArray *first = multiArrays[0];
    NSInteger rank = first->_rank;
    if (!rank) [NSException raise:NSInvalidArgumentException format:@"Scalars can't be concatenated."];
    if (axis < 0) axis += rank;
    axis = MIN(MAX(axis, 0), rank - 1);
    int64_t total = 0;
    NSUInteger k = 0;
    for (MLMultiArray *a in multiArrays) {
        for (NSInteger i = 0; i < MAX(rank, a->_rank); i++) {
            if (i < rank && i < a->_rank && (i == axis || a->_sizes[i] == first->_sizes[i])) continue;
            [NSException raise:NSInvalidArgumentException format:@"%lu-th input MLMultiArray has shape (%@) but the first input's shape is (%@); %ld-th dimension doesn't match.",
             (unsigned long)k, [a.shape componentsJoinedByString:@", "], [first.shape componentsJoinedByString:@", "], (long)i];
        }
        total += a->_sizes[axis];
        k++;
    }
    NSMutableArray *shape = [first.shape mutableCopy];
    shape[(NSUInteger)axis] = @(total);
    NSError *error;
    MLMultiArray *out = [[self alloc] initWithShape:shape dataType:dataType error:&error];
    if (!out) [NSException raise:NSInvalidArgumentException format:@"%@", error.localizedDescription];
    int64_t outer = 1, inner = 1;
    for (NSInteger i = 0; i < rank; i++) if (i < axis) outer *= first->_sizes[i]; else if (i > axis) inner *= first->_sizes[i];
    size_t size = FCMSizeOf(dataType);
    int64_t at = 0;
    for (MLMultiArray *a in multiArrays) {
        MLMultiArray *same = a;
        if (a.dataType != dataType || !a->_contiguous || a->_pixelBuffer) {
            same = [[MLMultiArray alloc] initWithShape:a.shape dataType:dataType error:NULL];
            [a transferToMultiArray:same];
        }
        size_t block = (size_t)(a->_sizes[axis] * inner) * size;
        for (int64_t i = 0; i < outer; i++) memcpy((char *)out->_data + (size_t)(i * total * inner + at) * size, (char *)same->_data + (size_t)i * block, block);
        at += a->_sizes[axis] * inner;
    }
    return out;
}

- (BOOL)isEqual:(id)object {
    if (self == object) return YES;
    if (![object isKindOfClass:MLMultiArray.class]) return NO;
    MLMultiArray *other = object;
    if (other->_dataType != _dataType || other->_rank != _rank || memcmp(other->_sizes, _sizes, (size_t)_rank * sizeof *_sizes)) return NO;
    size_t size = FCMSizeOf(_dataType), n = (size_t)_count;
    char *a = malloc(MAX(n, 1) * size), *b = malloc(MAX(n, 1) * size);
    [self fcm_copyTo:a];
    [other fcm_copyTo:b];
    BOOL same = YES;
    for (size_t i = 0; same && i < n; i++) same = value(a + i * size, _dataType) == value(b + i * size, _dataType);
    free(a);
    free(b);
    return same;
}
- (NSUInteger)hash {
    NSUInteger h = (NSUInteger)_dataType;
    for (NSInteger i = 0; i < _rank; i++) h = h * 31 + (NSUInteger)_sizes[i];
    return h;
}

- (NSString *)description {
    NSString *by = [_shape componentsJoinedByString:@" × "];
    NSMutableString *s = [NSMutableString stringWithFormat:@"%@ %@ %@", FCMDataTypeName(_dataType), by, _rank == 1 ? @"vector" : _rank == 2 ? @"matrix" : @"array"];
    if (_rank != 1 && _rank != 2) return s;
    int64_t row = _sizes[_rank - 1], rows = _rank == 2 ? _sizes[0] : 1;
    size_t size = FCMSizeOf(_dataType);
    char *a = malloc(MAX((size_t)_count, 1) * size);
    [self fcm_copyTo:a];
    [s appendString:@"\n["];
    for (int64_t i = 0; i < rows; i++) {
        if (i) [s appendString:row ? @";\n " : @";\n"];
        for (int64_t j = 0; j < row; j++)
            [s appendFormat:_dataType == MLMultiArrayDataTypeDouble || _dataType == MLMultiArrayDataTypeInt32 ? @"%s%.16g" : @"%s%.7g", j ? "," : "", value(a + (size_t)(i * row + j) * size, _dataType)];
    }
    free(a);
    [s appendString:@"]"];
    return s;
}

+ (BOOL)supportsSecureCoding { return YES; }
- (void)encodeWithCoder:(NSCoder *)coder {
    NSMutableData *data = [NSMutableData dataWithLength:(NSUInteger)_count * FCMSizeOf(_dataType)];
    [self fcm_copyTo:data.mutableBytes];
    // Written without gaps, and so with the strides of that
    NSMutableArray *strides = [NSMutableArray new];
    int64_t step = 1;
    for (NSInteger i = _rank - 1; i >= 0; i--) {
        [strides insertObject:@(step) atIndex:0];
        step *= _sizes[i];
    }
    [coder encodeObject:[data copy] forKey:@"dataPointer"];
    [coder encodeInteger:_dataType forKey:@"dataType"];
    [coder encodeBool:_pixelBuffer != NULL forKey:@"isBackedByPixelBuffer"];
    [coder encodeObject:_shape forKey:@"shape"];
    [coder encodeObject:strides forKey:@"strides"];
}
- (instancetype)initWithCoder:(NSCoder *)coder {
    if (!(self = [super init])) return nil;
    NSSet *numbers = [NSSet setWithObjects:NSArray.class, NSNumber.class, nil];
    NSArray *shape = [coder decodeObjectOfClasses:numbers forKey:@"shape"], *strides = [coder decodeObjectOfClasses:numbers forKey:@"strides"];
    NSData *data = [coder decodeObjectOfClass:NSData.class forKey:@"dataPointer"];
    MLMultiArrayDataType type = [coder decodeIntegerForKey:@"dataType"];
    for (NSArray *a in @[shape ?: @0, strides ?: @0]) {
        if (![a isKindOfClass:NSArray.class]) return nil;
        for (id n in a) if (![n isKindOfClass:NSNumber.class]) return nil;
    }
    if (!data || !FCMSizeOf(type) || [self fcm_setShape:shape strides:strides type:type] || data.length < (NSUInteger)_reach * FCMSizeOf(type)) return nil;
    _owned = YES;
    _data = calloc(MAX((size_t)_reach, 1), FCMSizeOf(type));
    if (!_data) return nil;
    memcpy(_data, data.bytes, (size_t)_reach * FCMSizeOf(type));
    return self;
}
@end
