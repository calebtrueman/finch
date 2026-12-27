// SPDX-License-Identifier: MIT OR Apache-2.0
// What a model says about its features.
#import "CoreMLInternal.h"

static BOOL same(id a, id b) { return a == b || [a isEqual:b]; }
// Equal by what they say
#define EQUAL(type, how) \
    - (BOOL)isEqual:(id)object { \
        if (self == object) return YES; \
        if (![object isKindOfClass:type.class]) return NO; \
        type *o = object; \
        return how; \
    }

static NSArray *arrayFor(NSCoder *coder, NSString *key, Class element) {
    NSArray *a = [coder decodeObjectOfClasses:[NSSet setWithObjects:NSArray.class, element, nil] forKey:key];
    if (![a isKindOfClass:NSArray.class]) return nil;
    for (id e in a) if (![e isKindOfClass:element]) return nil;
    return a;
}

@implementation MLImageSize
@synthesize pixelsWide = _pixelsWide, pixelsHigh = _pixelsHigh;
- (instancetype)initWithWide:(NSInteger)wide high:(NSInteger)high {
    if ((self = [super init])) {
        _pixelsWide = wide;
        _pixelsHigh = high;
    }
    return self;
}
- (NSString *)description { return [NSString stringWithFormat:@"%ld x %ld", (long)_pixelsWide, (long)_pixelsHigh]; }
EQUAL(MLImageSize, (o->_pixelsWide == _pixelsWide && o->_pixelsHigh == _pixelsHigh))
- (NSUInteger)hash { return (NSUInteger)(_pixelsWide * 31 + _pixelsHigh); }
+ (BOOL)supportsSecureCoding { return YES; }
- (void)encodeWithCoder:(NSCoder *)coder {
    [coder encodeInteger:_pixelsWide forKey:@"pixelsWide"];
    [coder encodeInteger:_pixelsHigh forKey:@"pixelsHigh"];
}
- (instancetype)initWithCoder:(NSCoder *)coder {
    return [self initWithWide:[coder decodeIntegerForKey:@"pixelsWide"] high:[coder decodeIntegerForKey:@"pixelsHigh"]];
}
@end

@implementation MLImageSizeConstraint
@synthesize type = _type, pixelsWideRange = _pixelsWideRange, pixelsHighRange = _pixelsHighRange, enumeratedImageSizes = _enumeratedImageSizes;
- (instancetype)initWithType:(MLImageSizeConstraintType)type wide:(NSRange)wide high:(NSRange)high sizes:(NSArray<MLImageSize *> *)sizes {
    if ((self = [super init])) {
        _type = type;
        _pixelsWideRange = wide;
        _pixelsHighRange = high;
        _enumeratedImageSizes = [sizes copy] ?: @[];
    }
    return self;
}
EQUAL(MLImageSizeConstraint, (o->_type == _type && NSEqualRanges(o->_pixelsWideRange, _pixelsWideRange) && NSEqualRanges(o->_pixelsHighRange, _pixelsHighRange)
      && same(o->_enumeratedImageSizes, _enumeratedImageSizes)))
- (NSUInteger)hash { return _pixelsWideRange.location * 31 + _pixelsHighRange.location; }
+ (BOOL)supportsSecureCoding { return YES; }
- (void)encodeWithCoder:(NSCoder *)coder {
    [coder encodeInteger:_type forKey:@"type"];
    [coder encodeObject:[NSValue valueWithRange:_pixelsWideRange] forKey:@"pixelsWideRange"];
    [coder encodeObject:[NSValue valueWithRange:_pixelsHighRange] forKey:@"pixelsHighRange"];
    [coder encodeObject:_enumeratedImageSizes forKey:@"enumeratedImageSizes"];
}
- (instancetype)initWithCoder:(NSCoder *)coder {
    NSValue *wide = [coder decodeObjectOfClass:NSValue.class forKey:@"pixelsWideRange"], *high = [coder decodeObjectOfClass:NSValue.class forKey:@"pixelsHighRange"];
    NSArray *sizes = arrayFor(coder, @"enumeratedImageSizes", MLImageSize.class);
    if (!wide || !high || !sizes || strcmp(wide.objCType, @encode(NSRange)) || strcmp(high.objCType, @encode(NSRange))) return nil;
    return [self initWithType:[coder decodeIntegerForKey:@"type"] wide:wide.rangeValue high:high.rangeValue sizes:sizes];
}
@end

@implementation MLImageConstraint
@synthesize pixelsHigh = _pixelsHigh, pixelsWide = _pixelsWide, pixelFormatType = _pixelFormatType, sizeConstraint = _sizeConstraint;
- (instancetype)initWithWide:(NSInteger)wide high:(NSInteger)high format:(OSType)format size:(MLImageSizeConstraint *)size {
    if ((self = [super init])) {
        _pixelsWide = wide;
        _pixelsHigh = high;
        _pixelFormatType = format;
        _sizeConstraint = size;
    }
    return self;
}
- (BOOL)fcm_allowsWide:(NSInteger)wide high:(NSInteger)high {
    if (_sizeConstraint.type == MLImageSizeConstraintTypeRange)
        return NSLocationInRange((NSUInteger)wide, _sizeConstraint.pixelsWideRange) && NSLocationInRange((NSUInteger)high, _sizeConstraint.pixelsHighRange);
    for (MLImageSize *s in _sizeConstraint.enumeratedImageSizes) if (s.pixelsWide == wide && s.pixelsHigh == high) return YES;
    return wide == _pixelsWide && high == _pixelsHigh;
}
- (NSString *)description {
    return [NSString stringWithFormat:@"%@, %ld x %ld", _pixelFormatType == kCVPixelFormatType_OneComponent8 ? @"Grayscale" : @"Color", (long)_pixelsWide, (long)_pixelsHigh];
}
EQUAL(MLImageConstraint, (o->_pixelsWide == _pixelsWide && o->_pixelsHigh == _pixelsHigh && o->_pixelFormatType == _pixelFormatType && same(o->_sizeConstraint, _sizeConstraint)))
- (NSUInteger)hash { return (NSUInteger)(_pixelsWide * 31 + _pixelsHigh); }
+ (BOOL)supportsSecureCoding { return YES; }
- (void)encodeWithCoder:(NSCoder *)coder {
    [coder encodeInteger:_pixelsWide forKey:@"pixelsWide"];
    [coder encodeInteger:_pixelsHigh forKey:@"pixelsHigh"];
    [coder encodeInteger:_pixelFormatType forKey:@"pixelType"];
    [coder encodeObject:_sizeConstraint forKey:@"sizeConstraint"];
}
- (instancetype)initWithCoder:(NSCoder *)coder {
    return [self initWithWide:[coder decodeIntegerForKey:@"pixelsWide"] high:[coder decodeIntegerForKey:@"pixelsHigh"]
                       format:(OSType)[coder decodeIntegerForKey:@"pixelType"] size:[coder decodeObjectOfClass:MLImageSizeConstraint.class forKey:@"sizeConstraint"]];
}
@end

@implementation MLMultiArrayShapeConstraint
@synthesize type = _type, sizeRangeForDimension = _sizeRangeForDimension, enumeratedShapes = _enumeratedShapes;
- (instancetype)initWithType:(MLMultiArrayShapeConstraintType)type ranges:(NSArray<NSValue *> *)ranges shapes:(NSArray *)shapes {
    if ((self = [super init])) {
        _type = type;
        _sizeRangeForDimension = [ranges copy] ?: @[];
        _enumeratedShapes = [shapes copy] ?: @[];
    }
    return self;
}
EQUAL(MLMultiArrayShapeConstraint, (o->_type == _type && same(o->_sizeRangeForDimension, _sizeRangeForDimension) && same(o->_enumeratedShapes, _enumeratedShapes)))
- (NSUInteger)hash { return _enumeratedShapes.hash; }
+ (BOOL)supportsSecureCoding { return YES; }
- (void)encodeWithCoder:(NSCoder *)coder {
    [coder encodeInteger:_type forKey:@"type"];
    [coder encodeObject:_sizeRangeForDimension forKey:@"sizeRangeForDimension"];
    [coder encodeObject:_enumeratedShapes forKey:@"shapeSet"];
}
- (instancetype)initWithCoder:(NSCoder *)coder {
    NSArray *ranges = arrayFor(coder, @"sizeRangeForDimension", NSValue.class);
    NSArray *shapes = [coder decodeObjectOfClasses:[NSSet setWithObjects:NSArray.class, NSNumber.class, nil] forKey:@"shapeSet"];
    if (!ranges || ![shapes isKindOfClass:NSArray.class]) return nil;
    for (NSValue *v in ranges) if (strcmp(v.objCType, @encode(NSRange))) return nil;
    for (NSArray *s in shapes) {
        if (![s isKindOfClass:NSArray.class]) return nil;
        for (id n in s) if (![n isKindOfClass:NSNumber.class]) return nil;
    }
    return [self initWithType:[coder decodeIntegerForKey:@"type"] ranges:ranges shapes:shapes];
}
@end

@implementation MLMultiArrayConstraint
@synthesize shape = _shape, dataType = _dataType, shapeConstraint = _shapeConstraint;
- (instancetype)initWithShape:(NSArray<NSNumber *> *)shape type:(MLMultiArrayDataType)type constraint:(MLMultiArrayShapeConstraint *)constraint {
    if ((self = [super init])) {
        _shape = [shape copy];
        _dataType = type;
        _shapeConstraint = constraint;
    }
    return self;
}
- (BOOL)fcm_allowsShape:(NSArray<NSNumber *> *)shape {
    if (_shapeConstraint.type != MLMultiArrayShapeConstraintTypeRange)
        return [_shapeConstraint.enumeratedShapes containsObject:shape] || [_shape isEqual:shape] || !_shape.count;
    NSArray *ranges = _shapeConstraint.sizeRangeForDimension;
    if (ranges.count != shape.count) return NO;
    for (NSUInteger i = 0; i < ranges.count; i++) if (!NSLocationInRange(shape[i].unsignedIntegerValue, [ranges[i] rangeValue])) return NO;
    return YES;
}
- (NSString *)description {
    if (!_dataType) return [NSString stringWithFormat:@"MLMultiArrayDataTypeInvalid (0), %@", _shape];
    return [NSString stringWithFormat:@"%@, %@", FCMDataTypeName(_dataType), [_shape componentsJoinedByString:@" × "]];
}
EQUAL(MLMultiArrayConstraint, (o->_dataType == _dataType && same(o->_shape, _shape) && same(o->_shapeConstraint, _shapeConstraint)))
- (NSUInteger)hash { return (NSUInteger)_dataType ^ _shape.hash; }
+ (BOOL)supportsSecureCoding { return YES; }
- (void)encodeWithCoder:(NSCoder *)coder {
    [coder encodeInteger:_dataType forKey:@"dataType"];
    [coder encodeObject:_shape forKey:@"shape"];
    [coder encodeObject:_shapeConstraint forKey:@"shapeConstraint"];
}
- (instancetype)initWithCoder:(NSCoder *)coder {
    return [self initWithShape:arrayFor(coder, @"shape", NSNumber.class) type:[coder decodeIntegerForKey:@"dataType"]
                    constraint:[coder decodeObjectOfClass:MLMultiArrayShapeConstraint.class forKey:@"shapeConstraint"]];
}
@end

@implementation MLDictionaryConstraint
@synthesize keyType = _keyType;
- (instancetype)initWithKeyType:(MLFeatureType)type {
    if ((self = [super init])) _keyType = type;
    return self;
}
- (NSString *)description { return _keyType == MLFeatureTypeString ? @"String → Double" : @"Int64 → Double"; }
EQUAL(MLDictionaryConstraint, (o->_keyType == _keyType))
- (NSUInteger)hash { return (NSUInteger)_keyType; }
+ (BOOL)supportsSecureCoding { return YES; }
- (void)encodeWithCoder:(NSCoder *)coder { [coder encodeInteger:_keyType forKey:@"keyType"]; }
- (instancetype)initWithCoder:(NSCoder *)coder { return [self initWithKeyType:[coder decodeIntegerForKey:@"keyType"]]; }
@end

@implementation MLSequenceConstraint
@synthesize valueDescription = _valueDescription, countRange = _countRange;
- (instancetype)initWithDescription:(MLFeatureDescription *)description range:(NSRange)range {
    if ((self = [super init])) {
        _valueDescription = description;
        _countRange = range;
    }
    return self;
}
EQUAL(MLSequenceConstraint, (same(o->_valueDescription, _valueDescription) && NSEqualRanges(o->_countRange, _countRange)))
- (NSUInteger)hash { return _valueDescription.hash; }
+ (BOOL)supportsSecureCoding { return YES; }
- (void)encodeWithCoder:(NSCoder *)coder {
    [coder encodeObject:_valueDescription forKey:@"valueDescription"];
    [coder encodeObject:[NSValue valueWithRange:_countRange] forKey:@"countRange"];
}
- (instancetype)initWithCoder:(NSCoder *)coder {
    NSValue *range = [coder decodeObjectOfClass:NSValue.class forKey:@"countRange"];
    if (!range || strcmp(range.objCType, @encode(NSRange))) return nil;
    return [self initWithDescription:[coder decodeObjectOfClass:MLFeatureDescription.class forKey:@"valueDescription"] range:range.rangeValue];
}
@end

@implementation MLStateConstraint
@synthesize bufferShape = _bufferShape, dataType = _dataType;
- (instancetype)initWithShape:(NSArray<NSNumber *> *)shape type:(MLMultiArrayDataType)type {
    if ((self = [super init])) {
        _bufferShape = [shape copy];
        _dataType = type;
    }
    return self;
}
- (NSString *)description {
    if (!_dataType) return [NSString stringWithFormat:@"MLMultiArrayDataTypeInvalid (0), %@", _bufferShape];
    return [NSString stringWithFormat:@"%@, %@", FCMDataTypeName(_dataType), [_bufferShape componentsJoinedByString:@" × "]];
}
EQUAL(MLStateConstraint, (o->_dataType == _dataType && same(o->_bufferShape, _bufferShape)))
- (NSUInteger)hash { return (NSUInteger)_dataType ^ _bufferShape.hash; }
+ (BOOL)supportsSecureCoding { return YES; }
- (void)encodeWithCoder:(NSCoder *)coder {
    [coder encodeObject:_bufferShape forKey:@"bufferShape"];
    [coder encodeInteger:_dataType forKey:@"dataType"];
}
- (instancetype)initWithCoder:(NSCoder *)coder {
    return [self initWithShape:arrayFor(coder, @"bufferShape", NSNumber.class) type:[coder decodeIntegerForKey:@"dataType"]];
}
@end

@implementation MLNumericConstraint
@synthesize minNumber = _minNumber, maxNumber = _maxNumber, enumeratedNumbers = _enumeratedNumbers;
- (NSString *)description { return [NSString stringWithFormat:@"minValue: %@ maxValue: %@", _minNumber, _maxNumber]; }
+ (BOOL)supportsSecureCoding { return YES; }
- (void)encodeWithCoder:(NSCoder *)coder {
    [coder encodeObject:_minNumber forKey:@"minNumber"];
    [coder encodeObject:_maxNumber forKey:@"maxNumber"];
    [coder encodeObject:_enumeratedNumbers forKey:@"enumeratedNumbers"];
}
- (instancetype)initWithCoder:(NSCoder *)coder {
    if (!(self = [super init])) return nil;
    _minNumber = [coder decodeObjectOfClass:NSNumber.class forKey:@"minNumber"];
    _maxNumber = [coder decodeObjectOfClass:NSNumber.class forKey:@"maxNumber"];
    _enumeratedNumbers = [coder decodeObjectOfClasses:[NSSet setWithObjects:NSSet.class, NSNumber.class, nil] forKey:@"enumeratedNumbers"];
    return self;
}
@end

@implementation MLParameterDescription
@synthesize key = _key, defaultValue = _defaultValue, numericConstraint = _numericConstraint;
- (NSString *)description { return [NSString stringWithFormat:@"parameterKey: %@\ndefaultValue: %@", _key, _defaultValue]; }
+ (BOOL)supportsSecureCoding { return YES; }
- (void)encodeWithCoder:(NSCoder *)coder {
    [coder encodeObject:_key forKey:@"key"];
    [coder encodeObject:_defaultValue forKey:@"defaultValue"];
    [coder encodeObject:_numericConstraint forKey:@"numericConstraint"];
}
- (instancetype)initWithCoder:(NSCoder *)coder {
    if (!(self = [super init])) return nil;
    _key = [coder decodeObjectOfClass:MLParameterKey.class forKey:@"key"];
    _defaultValue = [coder decodeObjectOfClass:NSNumber.class forKey:@"defaultValue"];
    _numericConstraint = [coder decodeObjectOfClass:MLNumericConstraint.class forKey:@"numericConstraint"];
    return self;
}
@end

@implementation MLFeatureDescription {
    id _constraint;
}
@synthesize name = _name, type = _type, optional = _optional;
- (instancetype)initWithName:(NSString *)name type:(MLFeatureType)type optional:(BOOL)optional constraint:(id)constraint {
    if ((self = [super init])) {
        _name = [name copy];
        _type = type;
        _optional = optional;
        _constraint = constraint;
    }
    return self;
}
- (id)fcm_constraint:(Class)class { return [_constraint isKindOfClass:class] ? _constraint : nil; }
- (MLMultiArrayConstraint *)multiArrayConstraint { return [self fcm_constraint:MLMultiArrayConstraint.class]; }
- (MLImageConstraint *)imageConstraint { return [self fcm_constraint:MLImageConstraint.class]; }
- (MLDictionaryConstraint *)dictionaryConstraint { return [self fcm_constraint:MLDictionaryConstraint.class]; }
- (MLSequenceConstraint *)sequenceConstraint { return [self fcm_constraint:MLSequenceConstraint.class]; }
- (MLStateConstraint *)stateConstraint { return [self fcm_constraint:MLStateConstraint.class]; }

- (BOOL)isAllowedValue:(MLFeatureValue *)value {
    if (!value || value.type != _type) return NO;
    if (value.undefined) return _optional;
    switch (_type) {
    case MLFeatureTypeMultiArray: {
        MLMultiArray *a = value.multiArrayValue;
        MLMultiArrayConstraint *c = self.multiArrayConstraint;
        return a && (!c || (a.dataType == c.dataType && [c fcm_allowsShape:a.shape]));
    }
    case MLFeatureTypeImage: {
        CVPixelBufferRef image = value.imageBufferValue;
        MLImageConstraint *c = self.imageConstraint;
        if (!image) return NO;
        if (!c) return YES;
        OSType format = CVPixelBufferGetPixelFormatType(image);
        BOOL color = c.pixelFormatType == kCVPixelFormatType_32BGRA;
        if (color ? format != kCVPixelFormatType_32BGRA && format != kCVPixelFormatType_32ARGB : format != c.pixelFormatType) return NO;
        return [c fcm_allowsWide:(NSInteger)CVPixelBufferGetWidth(image) high:(NSInteger)CVPixelBufferGetHeight(image)];
    }
    case MLFeatureTypeDictionary:
        for (id key in value.dictionaryValue)
            if (![key isKindOfClass:self.dictionaryConstraint.keyType == MLFeatureTypeString ? NSString.class : NSNumber.class]) return NO;
        return YES;
    case MLFeatureTypeSequence: {
        MLSequence *s = value.sequenceValue;
        MLSequenceConstraint *c = self.sequenceConstraint;
        NSUInteger n = s.type == MLFeatureTypeString ? s.stringValues.count : s.int64Values.count;
        return s && (!c || (s.type == c.valueDescription.type && NSLocationInRange(n, c.countRange)));
    }
    default: return YES;
    }
}
- (id)copyWithZone:(NSZone *)zone { return [[MLFeatureDescription allocWithZone:zone] initWithName:_name type:_type optional:_optional constraint:_constraint]; }
- (NSString *)description {
    static NSString *const names[] = {@"Invalid", @"Int", @"Double", @"String", @"Image", @"MultiArray", @"Dictionary", @"Sequence", @"State"};
    NSString *s = [NSString stringWithFormat:@"%@ : %@", _name, _type >= 0 && _type <= 8 ? names[_type] : @"Invalid"];
    return _constraint ? [s stringByAppendingFormat:@" (%@)", _constraint] : s;
}
EQUAL(MLFeatureDescription, (o->_type == _type && o->_optional == _optional && same(o->_name, _name) && same(o->_constraint, _constraint)))
- (NSUInteger)hash { return _name.hash ^ (NSUInteger)_type; }
+ (BOOL)supportsSecureCoding { return YES; }
- (void)encodeWithCoder:(NSCoder *)coder {
    [coder encodeObject:_name forKey:@"name"];
    [coder encodeInteger:_type forKey:@"type"];
    [coder encodeBool:_optional forKey:@"optional"];
    [coder encodeObject:_constraint forKey:@"constraints"];
}
- (instancetype)initWithCoder:(NSCoder *)coder {
    id constraint = [coder decodeObjectOfClasses:[NSSet setWithObjects:MLMultiArrayConstraint.class, MLImageConstraint.class, MLDictionaryConstraint.class,
                                                  MLSequenceConstraint.class, MLStateConstraint.class, nil] forKey:@"constraints"];
    return [self initWithName:[coder decodeObjectOfClass:NSString.class forKey:@"name"] type:[coder decodeIntegerForKey:@"type"]
                     optional:[coder decodeBoolForKey:@"optional"] constraint:constraint];
}
@end

@implementation MLModelDescription {
    NSString *_function;
    NSDictionary *_training;
    BOOL _updatable;
}
@synthesize inputDescriptionsByName = _inputs, outputDescriptionsByName = _outputs, stateDescriptionsByName = _states;
@synthesize predictedFeatureName = _label, predictedProbabilitiesName = _probabilities, metadata = _metadata, classLabels = _classes;
- (instancetype)initWithInputs:(NSDictionary *)inputs outputs:(NSDictionary *)outputs states:(NSDictionary *)states
                      training:(NSDictionary *)training label:(NSString *)label probabilities:(NSString *)probabilities
                       classes:(NSArray *)classes metadata:(NSDictionary *)metadata updatable:(BOOL)updatable function:(NSString *)function {
    if ((self = [super init])) {
        _inputs = [inputs copy];
        _outputs = [outputs copy];
        _states = [states copy];
        _training = [training copy];
        _label = [label copy];
        _probabilities = [probabilities copy];
        _classes = [classes copy];
        _metadata = [metadata copy];
        _updatable = updatable;
        _function = [function copy];
    }
    return self;
}
- (BOOL)isUpdatable { return _updatable; }
- (NSDictionary<NSString *, MLFeatureDescription *> *)trainingInputDescriptionsByName { return _training; }
- (NSDictionary<MLParameterKey *, MLParameterDescription *> *)parameterDescriptionsByKey { return nil; }
- (NSString *)description {
    NSString *(^list)(NSDictionary *) = ^(NSDictionary *d) {
        NSMutableArray *a = [NSMutableArray new];
        for (NSString *k in [d.allKeys sortedArrayUsingSelector:@selector(compare:)]) [a addObject:[d[k] description]];
        return a.description;
    };
    return [NSString stringWithFormat:@"functionName: %@\ninputs: %@\noutputs: %@\nstates: %@\npredictedFeatureName: %@\npredictedProbabilitiesName: %@\n"
            "classLabels: %@\nupdatable: %@\ntrainingInputs: %@\nparameters: %@\nmetadata: %@",
            _function, list(_inputs), list(_outputs), list(_states), _label, _probabilities, _classes, _updatable ? @"YES" : @"NO", list(_training), @[], _metadata];
}
EQUAL(MLModelDescription, (same(o->_inputs, _inputs) && same(o->_outputs, _outputs) && same(o->_states, _states) && same(o->_training, _training) && same(o->_label, _label)
      && same(o->_probabilities, _probabilities) && same(o->_classes, _classes) && same(o->_metadata, _metadata) && o->_updatable == _updatable))
- (NSUInteger)hash { return _inputs.count * 31 + _outputs.count; }
+ (BOOL)supportsSecureCoding { return YES; }
- (void)encodeWithCoder:(NSCoder *)coder {
    [coder encodeObject:_inputs forKey:@"inputDescriptionsByName"];
    [coder encodeObject:_outputs forKey:@"outputDescriptionsByName"];
    [coder encodeObject:_states forKey:@"stateDescriptionsByName"];
    [coder encodeObject:_training forKey:@"trainingInputDescriptionsByName"];
    [coder encodeObject:_label forKey:@"predictedFeatureName"];
    [coder encodeObject:_probabilities forKey:@"predictedProbabilitiesName"];
    [coder encodeObject:_classes forKey:@"classLabels"];
    [coder encodeObject:_metadata forKey:@"metadata"];
    [coder encodeBool:_updatable forKey:@"isUpdatable"];
    [coder encodeObject:_function forKey:@"functionName"];
}
- (instancetype)initWithCoder:(NSCoder *)coder {
    NSSet *features = [NSSet setWithObjects:NSDictionary.class, NSString.class, MLFeatureDescription.class, nil];
    NSMutableArray *sets = [NSMutableArray new];
    for (NSString *key in @[@"inputDescriptionsByName", @"outputDescriptionsByName", @"stateDescriptionsByName", @"trainingInputDescriptionsByName"]) {
        NSDictionary *d = [coder decodeObjectOfClasses:features forKey:key] ?: @{};
        if (![d isKindOfClass:NSDictionary.class]) return nil;
        for (id k in d) if (![k isKindOfClass:NSString.class] || ![d[k] isKindOfClass:MLFeatureDescription.class]) return nil;
        [sets addObject:d];
    }
    NSDictionary *metadata = [coder decodeObjectOfClasses:[NSSet setWithObjects:NSDictionary.class, NSString.class, nil] forKey:@"metadata"];
    NSArray *classes = [coder decodeObjectOfClasses:[NSSet setWithObjects:NSArray.class, NSString.class, NSNumber.class, nil] forKey:@"classLabels"];
    if ((metadata && ![metadata isKindOfClass:NSDictionary.class]) || (classes && ![classes isKindOfClass:NSArray.class])) return nil;
    return [self initWithInputs:sets[0] outputs:sets[1] states:sets[2] training:sets[3] label:[coder decodeObjectOfClass:NSString.class forKey:@"predictedFeatureName"]
                  probabilities:[coder decodeObjectOfClass:NSString.class forKey:@"predictedProbabilitiesName"] classes:classes metadata:metadata
                      updatable:[coder decodeBoolForKey:@"isUpdatable"] function:[coder decodeObjectOfClass:NSString.class forKey:@"functionName"]];
}
@end
