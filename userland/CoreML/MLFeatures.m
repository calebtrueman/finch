// SPDX-License-Identifier: MIT OR Apache-2.0
// Feature values, sequences, and the providers that hold them.
#import "CoreMLInternal.h"

NSError *FCMError(NSInteger code, NSString *format, ...) {
    va_list args;
    va_start(args, format);
    NSString *s = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    return [NSError errorWithDomain:MLModelErrorDomain code:code userInfo:@{NSLocalizedDescriptionKey: s}];
}
id FCMFail(NSError **error, NSInteger code, NSString *format, ...) {
    va_list args;
    va_start(args, format);
    NSString *s = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    if (error) *error = FCMError(code, @"%@", s);
    return nil;
}
BOOL FCMIsPixelBuffer(id object) { return object && CFGetTypeID((__bridge CFTypeRef)object) == CVPixelBufferGetTypeID(); }

@implementation MLSequence {
    NSArray *_values;
}
@synthesize type = _type;
- (instancetype)initWithType:(MLFeatureType)type values:(NSArray *)values {
    if ((self = [super init])) {
        _type = type;
        _values = [values copy] ?: @[];
    }
    return self;
}
+ (instancetype)emptySequenceWithType:(MLFeatureType)type { return [[self alloc] initWithType:type values:@[]]; }
+ (instancetype)sequenceWithStringArray:(NSArray<NSString *> *)v { return [[self alloc] initWithType:MLFeatureTypeString values:v]; }
+ (instancetype)sequenceWithInt64Array:(NSArray<NSNumber *> *)v { return [[self alloc] initWithType:MLFeatureTypeInt64 values:v]; }
- (NSArray<NSString *> *)stringValues { return _type == MLFeatureTypeString ? _values : @[]; }
- (NSArray<NSNumber *> *)int64Values { return _type == MLFeatureTypeInt64 ? _values : @[]; }
+ (BOOL)supportsSecureCoding { return YES; }
- (void)encodeWithCoder:(NSCoder *)coder {
    [coder encodeInteger:_type forKey:@"type"];
    [coder encodeObject:_values forKey:@"values"];
}
- (instancetype)initWithCoder:(NSCoder *)coder {
    MLFeatureType type = [coder decodeIntegerForKey:@"type"];
    NSArray *values = [coder decodeObjectOfClasses:[NSSet setWithObjects:NSArray.class, NSNumber.class, NSString.class, nil] forKey:@"values"];
    if (![values isKindOfClass:NSArray.class]) return nil;
    for (id v in values) if (![v isKindOfClass:type == MLFeatureTypeString ? NSString.class : NSNumber.class]) return nil;
    return [self initWithType:type values:values];
}
@end

@implementation MLFeatureValue {
    id _value;       // nil when undefined, or when nil was given
}
@synthesize type = _type, undefined = _undefined;

- (instancetype)initWithType:(MLFeatureType)type value:(id)value undefined:(BOOL)undefined {
    if ((self = [super init])) {
        _type = type;
        _value = value;
        _undefined = undefined;
    }
    return self;
}
+ (instancetype)featureValueWithInt64:(int64_t)v { return [[self alloc] initWithType:MLFeatureTypeInt64 value:@(v) undefined:NO]; }
+ (instancetype)featureValueWithDouble:(double)v { return [[self alloc] initWithType:MLFeatureTypeDouble value:@(v) undefined:NO]; }
+ (instancetype)featureValueWithString:(NSString *)v { return [[self alloc] initWithType:MLFeatureTypeString value:[v copy] undefined:NO]; }
+ (instancetype)featureValueWithMultiArray:(MLMultiArray *)v { return [[self alloc] initWithType:MLFeatureTypeMultiArray value:v undefined:NO]; }
+ (instancetype)featureValueWithPixelBuffer:(CVPixelBufferRef)v { return [[self alloc] initWithType:MLFeatureTypeImage value:(__bridge id)v undefined:NO]; }
+ (instancetype)featureValueWithSequence:(MLSequence *)v { return [[self alloc] initWithType:MLFeatureTypeSequence value:v undefined:NO]; }
+ (instancetype)undefinedFeatureValueWithType:(MLFeatureType)type { return [[self alloc] initWithType:type value:nil undefined:YES]; }
+ (instancetype)featureValueWithDictionary:(NSDictionary<id, NSNumber *> *)value error:(NSError **)error {
    for (id key in value) if (![key isKindOfClass:NSString.class] && ![key isKindOfClass:NSNumber.class])
        return FCMFail(error, MLModelErrorFeatureType, @"Dictionary keys must be NSStrings or NSNumbers.");
    return [[self alloc] initWithType:MLFeatureTypeDictionary value:[value copy] undefined:NO];
}
+ (instancetype)fcm_valueOfObject:(id)v {
    if ([v isKindOfClass:MLFeatureValue.class]) return v;
    if ([v isKindOfClass:MLMultiArray.class]) return [self featureValueWithMultiArray:v];
    if ([v isKindOfClass:NSString.class]) return [self featureValueWithString:v];
    if ([v isKindOfClass:MLSequence.class]) return [self featureValueWithSequence:v];
    if ([v isKindOfClass:NSNumber.class]) {
        char c = ((NSNumber *)v).objCType[0];
        return c == 'f' || c == 'd' ? [self featureValueWithDouble:[v doubleValue]] : [self featureValueWithInt64:[v longLongValue]];
    }
    if ([v isKindOfClass:NSDictionary.class]) {
        MLFeatureValue *d = [self featureValueWithDictionary:v error:NULL];
        if (d) return d;
    }
    if (FCMIsPixelBuffer(v)) return [self featureValueWithPixelBuffer:(__bridge CVPixelBufferRef)v];
    if ([v isKindOfClass:NSArray.class] && [v count]) {
        BOOL strings = YES, numbers = YES;
        for (id e in v) {
            strings &= [e isKindOfClass:NSString.class];
            numbers &= [e isKindOfClass:NSNumber.class];
        }
        if (strings) return [self featureValueWithSequence:[MLSequence sequenceWithStringArray:v]];
        if (numbers) return [self featureValueWithSequence:[MLSequence sequenceWithInt64Array:v]];
    }
    return [[self alloc] initWithType:MLFeatureTypeInvalid value:v == NSNull.null ? nil : v undefined:NO];
}

- (int64_t)int64Value { return _type == MLFeatureTypeInt64 ? [_value longLongValue] : 0; }
- (double)doubleValue { return _type == MLFeatureTypeDouble ? [_value doubleValue] : 0; }
- (NSString *)stringValue { return _type == MLFeatureTypeString ? _value : nil; }
- (MLMultiArray *)multiArrayValue { return _type == MLFeatureTypeMultiArray ? _value : nil; }
- (NSDictionary<id, NSNumber *> *)dictionaryValue { return _type == MLFeatureTypeDictionary ? _value : nil; }
- (CVPixelBufferRef)imageBufferValue { return _type == MLFeatureTypeImage ? (__bridge CVPixelBufferRef)_value : NULL; }
- (MLSequence *)sequenceValue { return _type == MLFeatureTypeSequence ? _value : nil; }

- (BOOL)isEqualToFeatureValue:(MLFeatureValue *)other {
    if (!other) return NO;
    if (self == other) return YES;
    if (_undefined || other->_undefined) return _undefined && other->_undefined && _type == other->_type;
    BOOL numbers = [_value isKindOfClass:NSNumber.class] && [other->_value isKindOfClass:NSNumber.class];
    if (!numbers && _type != other->_type) return NO;
    return _value == other->_value || [_value isEqual:other->_value];
}
- (BOOL)isEqual:(id)object { return [object isKindOfClass:MLFeatureValue.class] && [self isEqualToFeatureValue:object]; }
- (NSUInteger)hash { return [_value isKindOfClass:MLMultiArray.class] || [_value isKindOfClass:NSObject.class] ? [_value hash] : (NSUInteger)_type; }
- (id)copyWithZone:(NSZone *)zone { return [[MLFeatureValue allocWithZone:zone] initWithType:_type value:_value undefined:_undefined]; }
- (NSString *)description {
    static NSString *const names[] = {@"Invalid", @"Int", @"Double", @"String", @"Image", @"MultiArray", @"Dictionary", @"Sequence", @"State"};
    NSString *name = _type >= 0 && _type <= 8 ? names[_type] : @"Invalid";
    return [NSString stringWithFormat:@"%@ : %@", name, _value];
}

+ (BOOL)supportsSecureCoding { return YES; }
- (void)encodeWithCoder:(NSCoder *)coder {
    [coder encodeInteger:_type forKey:@"type"];
    [coder encodeBool:_undefined forKey:@"undefined"];
    CVPixelBufferRef image = self.imageBufferValue;
    if (!image) {
        [coder encodeObject:_value forKey:@"value"];
        return;
    }
    if (CVPixelBufferIsPlanar(image)) {
        [coder failWithError:FCMError(MLModelErrorGeneric, @"Planar images can't be archived.")];
        return;
    }
    CVPixelBufferLockBaseAddress(image, kCVPixelBufferLock_ReadOnly);
    size_t row = CVPixelBufferGetBytesPerRow(image), high = CVPixelBufferGetHeight(image);
    [coder encodeObject:[NSData dataWithBytes:CVPixelBufferGetBaseAddress(image) length:row * high] forKey:@"dataPointer"];
    CVPixelBufferUnlockBaseAddress(image, kCVPixelBufferLock_ReadOnly);
    [coder encodeInteger:CVPixelBufferGetPixelFormatType(image) forKey:@"format"];
    [coder encodeInteger:(NSInteger)high forKey:@"height"];
    [coder encodeInteger:(NSInteger)CVPixelBufferGetWidth(image) forKey:@"width"];
    [coder encodeInteger:(NSInteger)row forKey:@"rowBytes"];
}
- (instancetype)initWithCoder:(NSCoder *)coder {
    MLFeatureType type = [coder decodeIntegerForKey:@"type"];
    BOOL undefined = [coder decodeBoolForKey:@"undefined"];
    if (type != MLFeatureTypeImage || undefined || ![coder containsValueForKey:@"dataPointer"]) {
        Class expected[] = {NSObject.class, NSNumber.class, NSNumber.class, NSString.class, NSNull.class, MLMultiArray.class, NSDictionary.class, MLSequence.class, NSNull.class};
        if (type < 0 || type > 8) return nil;
        id value = [coder decodeObjectOfClasses:[NSSet setWithObjects:NSNumber.class, NSString.class, NSDictionary.class, MLMultiArray.class, MLSequence.class, nil] forKey:@"value"];
        if (value && ![value isKindOfClass:expected[type]]) return nil;
        return [self initWithType:type value:value undefined:undefined];
    }
    NSData *data = [coder decodeObjectOfClass:NSData.class forKey:@"dataPointer"];
    NSInteger wide = [coder decodeIntegerForKey:@"width"], high = [coder decodeIntegerForKey:@"height"], row = [coder decodeIntegerForKey:@"rowBytes"];
    if (wide <= 0 || high <= 0 || row <= 0 || wide > 1 << 20 || high > 1 << 20 || row > 1 << 26 || data.length < (NSUInteger)row * (NSUInteger)high) return nil;
    CVPixelBufferRef image = NULL;
    if (CVPixelBufferCreate(NULL, (size_t)wide, (size_t)high, (OSType)[coder decodeIntegerForKey:@"format"], NULL, &image)) return nil;
    CVPixelBufferLockBaseAddress(image, 0);
    size_t to = CVPixelBufferGetBytesPerRow(image);
    char *base = CVPixelBufferGetBaseAddress(image);
    for (size_t y = 0; base && y < (size_t)high; y++) memcpy(base + y * to, (const char *)data.bytes + y * (size_t)row, MIN(to, (size_t)row));
    CVPixelBufferUnlockBaseAddress(image, 0);
    return [self initWithType:type value:CFBridgingRelease(image) undefined:NO];
}
@end

@implementation MLDictionaryFeatureProvider
@synthesize dictionary = _dictionary;
- (instancetype)initWithValues:(NSDictionary<NSString *, MLFeatureValue *> *)values {
    if ((self = [super init])) _dictionary = [values copy] ?: @{};
    return self;
}
- (instancetype)init { return [self initWithValues:@{}]; }
- (instancetype)initWithDictionary:(NSDictionary<NSString *, id> *)dictionary error:(NSError **)error {
    NSMutableDictionary *values = [NSMutableDictionary dictionaryWithCapacity:dictionary.count];
    for (NSString *name in dictionary) values[name] = [MLFeatureValue fcm_valueOfObject:dictionary[name]];
    return [self initWithValues:values];
}
- (NSSet<NSString *> *)featureNames { return [NSSet setWithArray:_dictionary.allKeys]; }
- (MLFeatureValue *)featureValueForName:(NSString *)name { return name ? _dictionary[name] : nil; }
- (MLFeatureValue *)objectForKeyedSubscript:(NSString *)name { return [self featureValueForName:name]; }
- (NSUInteger)countByEnumeratingWithState:(NSFastEnumerationState *)state objects:(id __unsafe_unretained _Nullable[])buffer count:(NSUInteger)n {
    return [_dictionary countByEnumeratingWithState:state objects:buffer count:n];
}
- (NSString *)description {
    NSMutableString *s = [NSMutableString new];
    for (NSString *name in _dictionary) [s appendFormat:@"%@ = %@ \n", name, _dictionary[name]];
    return s;
}
+ (BOOL)supportsSecureCoding { return YES; }
- (void)encodeWithCoder:(NSCoder *)coder { [coder encodeObject:_dictionary forKey:@"dictionary"]; }
- (instancetype)initWithCoder:(NSCoder *)coder {
    NSDictionary *d = [coder decodeObjectOfClasses:[NSSet setWithObjects:NSDictionary.class, NSString.class, MLFeatureValue.class, nil] forKey:@"dictionary"];
    if (![d isKindOfClass:NSDictionary.class]) return nil;
    for (id key in d) if (![key isKindOfClass:NSString.class] || ![d[key] isKindOfClass:MLFeatureValue.class]) return nil;
    return [self initWithValues:d];
}
@end

@implementation MLArrayBatchProvider
@synthesize array = _array;
- (instancetype)initWithFeatureProviderArray:(NSArray<id<MLFeatureProvider>> *)array {
    if ((self = [super init])) _array = [array copy] ?: @[];
    return self;
}
- (instancetype)init { return [self initWithFeatureProviderArray:@[]]; }
- (instancetype)initWithDictionary:(NSDictionary<NSString *, NSArray *> *)dictionary error:(NSError **)error {
    NSArray *names = [dictionary.allKeys sortedArrayUsingSelector:@selector(compare:)];
    NSUInteger n = names.count ? dictionary[names[0]].count : 0;
    NSMutableArray<NSMutableDictionary *> *rows = [NSMutableArray new];
    for (NSUInteger i = 0; i < n; i++) [rows addObject:[NSMutableDictionary new]];
    for (NSString *name in names) {
        NSArray *values = dictionary[name];
        if (values.count != n) return FCMFail(error, MLModelErrorGeneric, @"The must be the same value count for each feature. Feature '%@' has %lu values. Expected %lu",
                                               name, (unsigned long)values.count, (unsigned long)n);
        // One type for all; NSNull stands for an undefined value of it
        MLFeatureType type = MLFeatureTypeInvalid;
        NSMutableArray *boxed = [NSMutableArray new];
        for (id v in values) {
            MLFeatureValue *f = v == NSNull.null ? nil : [MLFeatureValue fcm_valueOfObject:v];
            [boxed addObject:f ?: NSNull.null];
            if (!f) continue;
            if (type != MLFeatureTypeInvalid && f.type != type) {
                if (error) *error = [NSError errorWithDomain:MLModelErrorDomain code:MLModelErrorGeneric userInfo:@{
                    NSLocalizedDescriptionKey: [NSString stringWithFormat:@"Failed to determine type of feature '%@'.", name],
                    NSUnderlyingErrorKey: FCMError(MLModelErrorFeatureType, @"Inconsistent value types in array")}];
                return nil;
            }
            type = f.type;
        }
        for (NSUInteger i = 0; i < n; i++) rows[i][name] = boxed[i] == NSNull.null ? [MLFeatureValue undefinedFeatureValueWithType:type] : boxed[i];
    }
    NSMutableArray *providers = [NSMutableArray new];
    for (NSDictionary *row in rows) [providers addObject:[[MLDictionaryFeatureProvider alloc] initWithValues:row]];
    return [self initWithFeatureProviderArray:providers];
}
- (NSInteger)count { return (NSInteger)_array.count; }
- (id<MLFeatureProvider>)featuresAtIndex:(NSInteger)index { return _array[(NSUInteger)index]; }
@end
