/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* What a camera extension and its clients tell each other: property values, stream formats,
 * scheduled output and clock settings. */
#import "CMIOInternal.h"

/* CoreMediaIO's own objects can go in an archive for another process only. Finch has no
 * camera clients in other processes yet, so there's no format for them there either. */
static void refuse_archive(id object, NSCoder *coder) {
    if (![coder isKindOfClass:NSXPCCoder.class])
        [NSException raise:NSInvalidArgumentException format:@"%@ can only be encoded as part of an xpc message", object];
    [NSException raise:NSInvalidArgumentException format:@"%@ can't be sent to another process", object];
}

static NSInteger type_of(id value) {
    if ([value isKindOfClass:NSString.class]) return StringType;
    if ([value isKindOfClass:NSData.class]) return DataType;
    if ([value isKindOfClass:NSNumber.class]) return NumberType;
    if ([value isKindOfClass:CMIOExtensionStreamFormat.class]) return FormatType;
    if ([value isKindOfClass:NSDictionary.class]) return DictionaryType;
    if ([value isKindOfClass:NSArray.class]) return ArrayType;
    return 0;
}

static bool same(id a, id b) { return a == b || [a isEqual:b]; }

static NSSet *value_classes(void) {
    return [NSSet setWithObjects:NSDictionary.class, NSArray.class, NSString.class, NSData.class, NSNumber.class,
                                 CMIOExtensionStreamFormat.class, nil];
}

@implementation CMIOExtensionPropertyAttributes {
    NSString *_description;
}
@synthesize minValue = _minValue, maxValue = _maxValue, validValues = _validValues, readOnly = _readOnly, objectType = _objectType;

+ (instancetype)propertyAttributesWithMinValue:(id)min maxValue:(id)max validValues:(NSArray *)valid readOnly:(BOOL)readOnly {
    return [[self alloc] initWithMinValue:min maxValue:max validValues:valid readOnly:readOnly];
}

+ (CMIOExtensionPropertyAttributes *)readOnlyPropertyAttribute {
    static CMIOExtensionPropertyAttributes *attributes;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        attributes = [[self alloc] initWithMinValue:nil maxValue:nil validValues:nil readOnly:YES];
    });
    return attributes;
}

/* All the values have to be of one type. Of the valid ones only the first is looked at. */
- (instancetype)initWithMinValue:(id)min maxValue:(id)max validValues:(NSArray *)valid readOnly:(BOOL)readOnly {
    if (!(self = [super init])) return nil;
    id values[] = {min, max, valid.firstObject};
    for (int i = 0; i < 3; i++) {
        id value = values[i];
        if (!value) continue;
        NSInteger type = type_of(value);
        if (!type)
            [NSException raise:NSInvalidArgumentException
                        format:@"value argument must be a NSString or a NSData or a NSNumber or a "
                               @"CMIOExtensionStreamFormat or a NSDictionary or a NSArray"];
        if (_objectType && type != _objectType)
            [NSException raise:NSInvalidArgumentException format:@"value argument must be the same type"];
        _objectType = type;
    }
    if (!_objectType) _objectType = NoType;
    _minValue = [min copy];
    _maxValue = [max copy];
    _validValues = [valid copy];
    _readOnly = readOnly;
    _description = [NSString stringWithFormat:@"<CMIOExtensionPropertyAttributes: %@:%@:%@:(%c)>", _minValue, _maxValue,
                                              _validValues, readOnly ? 'Y' : 'N'];
    return self;
}

- (NSString *)description { return _description; }

- (id)copyWithZone:(NSZone *)zone {
    return [[CMIOExtensionPropertyAttributes allocWithZone:zone] initWithMinValue:_minValue maxValue:_maxValue
                                                                      validValues:_validValues readOnly:_readOnly];
}

- (NSUInteger)hash { return [super hash]; }
- (BOOL)isEqual:(CMIOExtensionPropertyAttributes *)other {
    if (other == self) return YES;
    return [other isKindOfClass:CMIOExtensionPropertyAttributes.class] && same(_minValue, other.minValue)
        && same(_maxValue, other.maxValue) && same(_validValues, other.validValues) && _readOnly == other.readOnly;
}

+ (BOOL)supportsSecureCoding { return YES; }

- (void)encodeWithCoder:(NSCoder *)coder {
    if (_minValue) [coder encodeObject:_minValue forKey:@"min"];
    if (_maxValue) [coder encodeObject:_maxValue forKey:@"max"];
    if (_validValues) [coder encodeObject:_validValues forKey:@"validValues"];
    [coder encodeBool:_readOnly forKey:@"readonly"];
}

- (instancetype)initWithCoder:(NSCoder *)coder {
    NSSet *classes = value_classes();
    id min = [coder decodeObjectOfClasses:classes forKey:@"min"], max = [coder decodeObjectOfClasses:classes forKey:@"max"];
    id valid = [coder decodeObjectOfClasses:classes forKey:@"validValues"];
    if (valid && ![valid isKindOfClass:NSArray.class]) return nil;
    return [self initWithMinValue:min maxValue:max validValues:valid readOnly:[coder decodeBoolForKey:@"readonly"]];
}
@end

@implementation CMIOExtensionPropertyState {
    NSString *_description;
}
@synthesize value = _value, attributes = _attributes, objectType = _objectType;

+ (instancetype)propertyStateWithValue:(id)value { return [[self alloc] initWithValue:value]; }
+ (instancetype)propertyStateWithValue:(id)value attributes:(CMIOExtensionPropertyAttributes *)attributes {
    return [[self alloc] initWithValue:value attributes:attributes];
}
- (instancetype)initWithValue:(id)value { return [self initWithValue:value attributes:nil]; }

- (instancetype)initWithValue:(id)value attributes:(CMIOExtensionPropertyAttributes *)attributes {
    if (!(self = [super init])) return nil;
    _objectType = value ? type_of(value) : NoType;
    /* Apple's also takes a pixel buffer, though it doesn't say so. */
    if (!_objectType && CFGetTypeID((__bridge CFTypeRef)value) == CVPixelBufferGetTypeID()) _objectType = 9;
    if (!_objectType)
        [NSException raise:NSInvalidArgumentException
                    format:@"value argument must be a NSString or a NSData or a NSNumber or a CMIOExtensionStreamFormat"];
    if (attributes && attributes.objectType != NoType && attributes.objectType != _objectType)
        [NSException raise:NSInvalidArgumentException format:@"value argument must be the same type"];
    _value = _objectType == 9 ? value : [value copy];
    _attributes = attributes;
    _description = [NSString stringWithFormat:@"<CMIOExtensionPropertyState: value %@, attributes %@>", _value, attributes];
    return self;
}

- (NSString *)description { return _description; }

- (id)copyWithZone:(NSZone *)zone {
    return [[CMIOExtensionPropertyState allocWithZone:zone] initWithValue:_value attributes:_attributes];
}

- (NSUInteger)hash { return [super hash]; }
- (BOOL)isEqual:(CMIOExtensionPropertyState *)other {
    if (other == self) return YES;
    return [other isKindOfClass:CMIOExtensionPropertyState.class] && same(_value, other.value)
        && same(_attributes, other.attributes);
}

+ (BOOL)supportsSecureCoding { return YES; }

- (void)encodeWithCoder:(NSCoder *)coder {
    if (_value) [coder encodeObject:_value forKey:@"value"];
    if (_attributes) [coder encodeObject:_attributes forKey:@"attributes"];
}

- (instancetype)initWithCoder:(NSCoder *)coder {
    return [self initWithValue:[coder decodeObjectOfClasses:value_classes() forKey:@"value"]
                    attributes:[coder decodeObjectOfClass:CMIOExtensionPropertyAttributes.class forKey:@"attributes"]];
}
@end

@implementation CMIOExtensionStreamCustomClockConfiguration
@synthesize clockName = _clockName, sourceIdentifier = _sourceIdentifier, getTimeCallMinimumInterval = _getTimeCallMinimumInterval;
@synthesize numberOfEventsForRateSmoothing = _numberOfEventsForRateSmoothing;
@synthesize numberOfAveragesForRateSmoothing = _numberOfAveragesForRateSmoothing;

+ (instancetype)customClockConfigurationWithClockName:(NSString *)name sourceIdentifier:(NSUUID *)source
                           getTimeCallMinimumInterval:(CMTime)interval numberOfEventsForRateSmoothing:(uint32_t)events
                     numberOfAveragesForRateSmoothing:(uint32_t)averages {
    return [[self alloc] initWithClockName:name sourceIdentifier:source getTimeCallMinimumInterval:interval
            numberOfEventsForRateSmoothing:events numberOfAveragesForRateSmoothing:averages];
}

- (instancetype)initWithClockName:(NSString *)name sourceIdentifier:(NSUUID *)source
       getTimeCallMinimumInterval:(CMTime)interval numberOfEventsForRateSmoothing:(uint32_t)events
 numberOfAveragesForRateSmoothing:(uint32_t)averages {
    if (!(self = [super init])) return nil;
    NSString *wrong = !name ? @"Invalid clock name" : !source ? @"Invalid source identifier"
        : !events ? @"Invalid number of events for rate smoothing" : nil;
    if (wrong) [NSException raise:NSInvalidArgumentException format:@"%@", wrong];
    _clockName = [name copy];
    _sourceIdentifier = [source copy];
    _getTimeCallMinimumInterval = interval;
    _numberOfEventsForRateSmoothing = events;
    _numberOfAveragesForRateSmoothing = averages;
    return self;
}

- (id)copyWithZone:(NSZone *)zone {
    return [[CMIOExtensionStreamCustomClockConfiguration allocWithZone:zone]
        initWithClockName:_clockName sourceIdentifier:_sourceIdentifier getTimeCallMinimumInterval:_getTimeCallMinimumInterval
        numberOfEventsForRateSmoothing:_numberOfEventsForRateSmoothing
        numberOfAveragesForRateSmoothing:_numberOfAveragesForRateSmoothing];
}

- (NSUInteger)hash { return [super hash]; }
- (BOOL)isEqual:(CMIOExtensionStreamCustomClockConfiguration *)other {
    if (other == self) return YES;
    return [other isKindOfClass:CMIOExtensionStreamCustomClockConfiguration.class]
        && [_clockName isEqualToString:other.clockName] && [_sourceIdentifier isEqual:other.sourceIdentifier]
        && !CMTimeCompare(_getTimeCallMinimumInterval, other.getTimeCallMinimumInterval)
        && _numberOfEventsForRateSmoothing == other.numberOfEventsForRateSmoothing
        && _numberOfAveragesForRateSmoothing == other.numberOfAveragesForRateSmoothing;
}

+ (BOOL)supportsSecureCoding { return YES; }
- (void)encodeWithCoder:(NSCoder *)coder { refuse_archive(self, coder); }
- (instancetype)initWithCoder:(NSCoder *)coder {
    refuse_archive(self, coder);
    NSString *name = nil; /* not reached */
    NSUUID *source = nil;
    return [self initWithClockName:name sourceIdentifier:source getTimeCallMinimumInterval:kCMTimeInvalid
        numberOfEventsForRateSmoothing:0 numberOfAveragesForRateSmoothing:0];
}
@end

@implementation CMIOExtensionStreamFormat {
    NSString *_description;
}
@synthesize formatDescription = _formatDescription, minFrameDuration = _minFrameDuration, maxFrameDuration = _maxFrameDuration;
@synthesize validFrameDurations = _validFrameDurations;

+ (instancetype)streamFormatWithFormatDescription:(CMFormatDescriptionRef)format maxFrameDuration:(CMTime)max
                                 minFrameDuration:(CMTime)min validFrameDurations:(NSArray<NSDictionary *> *)valid {
    return [[self alloc] initWithFormatDescription:format maxFrameDuration:max minFrameDuration:min validFrameDurations:valid];
}

- (instancetype)initWithFormatDescription:(CMFormatDescriptionRef)format maxFrameDuration:(CMTime)max
                         minFrameDuration:(CMTime)min validFrameDurations:(NSArray<NSDictionary *> *)valid {
    if (!(self = [super init])) return nil;
    if (!format) return nil;
    _formatDescription = (CMFormatDescriptionRef)CFRetain(format);
    _minFrameDuration = min;
    _maxFrameDuration = max;
    _validFrameDurations = [valid copy];
    if (CMTIME_IS_VALID(min) && min.value && CMTIME_IS_VALID(max) && max.value)
        _description = [NSString stringWithFormat:@"<CMIOExtensionStreamFormat: format %@, min %ld ms, max %ld ms>", format,
                                                  (long)(CMTimeGetSeconds(min) * 1000), (long)(CMTimeGetSeconds(max) * 1000)];
    else
        _description = [NSString stringWithFormat:@"<CMIOExtensionStreamFormat: format %@>", format];
    return self;
}

- (void)dealloc {
    if (_formatDescription) CFRelease(_formatDescription);
}

- (NSString *)description { return _description; }

- (id)copyWithZone:(NSZone *)zone {
    return [[CMIOExtensionStreamFormat allocWithZone:zone]
        initWithFormatDescription:_formatDescription maxFrameDuration:_maxFrameDuration
                 minFrameDuration:_minFrameDuration validFrameDurations:_validFrameDurations];
}

- (NSUInteger)hash { return [super hash]; }
- (BOOL)isEqual:(CMIOExtensionStreamFormat *)other {
    if (other == self) return YES;
    return [other isKindOfClass:CMIOExtensionStreamFormat.class]
        && CMFormatDescriptionEqual(_formatDescription, other.formatDescription)
        && !CMTimeCompare(_minFrameDuration, other.minFrameDuration)
        && !CMTimeCompare(_maxFrameDuration, other.maxFrameDuration)
        && same(_validFrameDurations, other.validFrameDurations);
}

+ (BOOL)supportsSecureCoding { return YES; }
- (void)encodeWithCoder:(NSCoder *)coder { refuse_archive(self, coder); }
- (instancetype)initWithCoder:(NSCoder *)coder {
    refuse_archive(self, coder);
    CMFormatDescriptionRef format = NULL; /* not reached */
    return [self initWithFormatDescription:format maxFrameDuration:kCMTimeInvalid minFrameDuration:kCMTimeInvalid
                       validFrameDurations:nil];
}
@end

@implementation CMIOExtensionScheduledOutput {
    NSString *_description;
}
@synthesize sequenceNumber = _sequenceNumber, hostTimeInNanoseconds = _hostTimeInNanoseconds;

+ (instancetype)scheduledOutputWithSequenceNumber:(uint64_t)number hostTimeInNanoseconds:(uint64_t)time {
    return [[self alloc] initWithSequenceNumber:number hostTimeInNanoseconds:time];
}

- (instancetype)initWithSequenceNumber:(uint64_t)number hostTimeInNanoseconds:(uint64_t)time {
    if (!(self = [super init])) return nil;
    _sequenceNumber = number;
    _hostTimeInNanoseconds = time;
    /* The stray bracket is Apple's. */
    _description = [NSString stringWithFormat:@"<CMIOExtensionScheduledOutput: seqNum %lld, hostTime %.3f]>",
                                              (long long)number, (double)((float)time / 1e9f)];
    return self;
}

- (NSString *)description { return _description; }

- (id)copyWithZone:(NSZone *)zone {
    return [[CMIOExtensionScheduledOutput allocWithZone:zone] initWithSequenceNumber:_sequenceNumber
                                                              hostTimeInNanoseconds:_hostTimeInNanoseconds];
}

- (NSUInteger)hash { return [super hash]; }
- (BOOL)isEqual:(CMIOExtensionScheduledOutput *)other {
    if (other == self) return YES;
    return [other isKindOfClass:CMIOExtensionScheduledOutput.class] && _sequenceNumber == other.sequenceNumber
        && _hostTimeInNanoseconds == other.hostTimeInNanoseconds;
}

+ (BOOL)supportsSecureCoding { return YES; }
- (void)encodeWithCoder:(NSCoder *)coder {
    [coder encodeInt64:(int64_t)_sequenceNumber forKey:@"sequenceNumber"];
    [coder encodeInt64:(int64_t)_hostTimeInNanoseconds forKey:@"hostTimeInNanoseconds"];
}
- (instancetype)initWithCoder:(NSCoder *)coder {
    return [self initWithSequenceNumber:(uint64_t)[coder decodeInt64ForKey:@"sequenceNumber"]
                  hostTimeInNanoseconds:(uint64_t)[coder decodeInt64ForKey:@"hostTimeInNanoseconds"]];
}
@end
