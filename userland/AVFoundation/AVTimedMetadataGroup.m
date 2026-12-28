/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Metadata groups keep their items with the time or dates that describe them. */
#import "AVFInternal.h"
#import <AVFoundation/AVTimedMetadataGroup.h>

@interface AVMetadataGroup ()
- (instancetype)initWithFinchItems:(NSArray<AVMetadataItem *> *)items;
- (void)_finchSetItems:(NSArray<AVMetadataItem *> *)items;
@end

@interface AVTimedMetadataGroup ()
- (instancetype)initWithFinchItems:(NSArray<AVMetadataItem *> *)items timeRange:(CMTimeRange)timeRange;
- (void)_finchSetTimeRange:(CMTimeRange)timeRange;
@end

@interface AVDateRangeMetadataGroup ()
- (instancetype)initWithFinchItems:(NSArray<AVMetadataItem *> *)items startDate:(NSDate *)startDate endDate:(NSDate *)endDate;
- (void)_finchSetStartDate:(NSDate *)startDate;
- (void)_finchSetEndDate:(NSDate *)endDate;
@end

@implementation AVMetadataGroup {
    NSArray<AVMetadataItem *> *_finchItems;
}

- (instancetype)initWithFinchItems:(NSArray<AVMetadataItem *> *)items
{
    if ((self = [super init]))
        [self _finchSetItems:items];
    return self;
}

- (void)_finchSetItems:(NSArray<AVMetadataItem *> *)items
{
    _finchItems = [items copy] ?: @[];
}

- (NSArray<AVMetadataItem *> *)items { return _finchItems ?: @[]; }
- (NSString *)classifyingLabel { return nil; }
- (NSString *)uniqueID { return nil; }
@end

@implementation AVTimedMetadataGroup {
    CMTimeRange _finchTimeRange;
}

- (instancetype)initWithItems:(NSArray<AVMetadataItem *> *)items timeRange:(CMTimeRange)timeRange
{
    return [self initWithFinchItems:items timeRange:timeRange];
}

- (instancetype)initWithFinchItems:(NSArray<AVMetadataItem *> *)items timeRange:(CMTimeRange)timeRange
{
    if ((self = [super initWithFinchItems:items]))
        _finchTimeRange = timeRange;
    return self;
}

- (instancetype)initWithSampleBuffer:(CMSampleBufferRef)sampleBuffer
{
    if (!sampleBuffer || !CMSampleBufferGetNumSamples(sampleBuffer))
        return nil;
    CMTimeRange range = CMTimeRangeMake(CMSampleBufferGetOutputPresentationTimeStamp(sampleBuffer), CMSampleBufferGetOutputDuration(sampleBuffer));
    return [self initWithFinchItems:AVFTimedMetadataItems(sampleBuffer, range) timeRange:range];
}

- (CMTimeRange)timeRange { return _finchTimeRange; }
- (void)_finchSetTimeRange:(CMTimeRange)timeRange { _finchTimeRange = timeRange; }

- (CMMetadataFormatDescriptionRef)copyFormatDescription
{
    NSMutableArray *specifications = [NSMutableArray arrayWithCapacity:self.items.count];
    for (AVMetadataItem *item in self.items) {
        NSString *type = AVFMetadataTypeOfItem(item), *problem = nil;
        if (!item.identifier)
            problem = [NSString stringWithFormat:@"Metadata item %p has no identifier.  If the item was given a key and key space, use "
                                                 @"+[AVMetadataItem identifierForKey:keySpace:] to check whether an identifier can be made from that key and key space", item];
        else if (!type)
            problem = [NSString stringWithFormat:@"Metadata item %p has no data type", item];
        if (problem)
            [NSException raise:NSInternalInconsistencyException format:@"*** -[AVTimedMetadataGroup copyFormatDescription] Cannot create format description for metadata group %p: %@", self, problem];
        if (!CMMetadataDataTypeRegistryDataTypeIsRegistered((__bridge CFStringRef)type))
            [NSException raise:NSInvalidArgumentException
                        format:@"*** -[AVTimedMetadataGroup copyFormatDescription] Cannot create format description for metadata group %p: Data type \"%@\" does not conform to "
                               @"any built-in data type.  See CMMetadataDataTypeRegistryRegisterDataType.", self, type];
        NSMutableDictionary *specification = [NSMutableDictionary dictionaryWithObjectsAndKeys:
            item.identifier, (__bridge NSString *)kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier,
            type, (__bridge NSString *)kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType, nil];
        if (item.extendedLanguageTag)
            specification[(__bridge NSString *)kCMMetadataFormatDescriptionMetadataSpecificationKey_ExtendedLanguageTag] = item.extendedLanguageTag;
        [specifications addObject:specification];
    }
    CMMetadataFormatDescriptionRef description = NULL;
    OSStatus status = CMMetadataFormatDescriptionCreateWithMetadataSpecifications(kCFAllocatorDefault,
        kCMMetadataFormatType_Boxed, (__bridge CFArrayRef)specifications, &description);
    return status == noErr ? description : NULL;
}

- (NSString *)description
{
    CMTimeRange range = _finchTimeRange;
    NSString *(^told)(CMTime) = ^(CMTime t) {
        return CMTIME_IS_NUMERIC(t) ? [NSString stringWithFormat:@"{%lld/%d = %.3f}", t.value, t.timescale, CMTimeGetSeconds(t)] : (__bridge_transfer NSString *)CMTimeCopyDescription(NULL, t);
    };
    return [NSString stringWithFormat:@"<%@: %p, timeRange={%@, %@}, items=%@>", NSStringFromClass(self.class), self, told(range.start), told(range.duration), self.items];
}

- (id)copyWithZone:(NSZone *)zone
{
    return [[AVTimedMetadataGroup allocWithZone:zone] initWithFinchItems:self.items timeRange:self.timeRange];
}

- (id)mutableCopyWithZone:(NSZone *)zone
{
    AVMutableTimedMetadataGroup *copy = [[AVMutableTimedMetadataGroup allocWithZone:zone] initWithFinchItems:self.items timeRange:self.timeRange];
    return copy;
}
@end

@implementation AVMutableTimedMetadataGroup
- (void)setItems:(NSArray<AVMetadataItem *> *)items { [self _finchSetItems:items]; }
- (void)setTimeRange:(CMTimeRange)timeRange { [self _finchSetTimeRange:timeRange]; }
@end

@implementation AVDateRangeMetadataGroup {
    NSDate *_finchStartDate;
    NSDate *_finchEndDate;
}

- (instancetype)initWithItems:(NSArray<AVMetadataItem *> *)items startDate:(NSDate *)startDate endDate:(NSDate *)endDate
{
    return [self initWithFinchItems:items startDate:startDate endDate:endDate];
}

- (instancetype)initWithFinchItems:(NSArray<AVMetadataItem *> *)items startDate:(NSDate *)startDate endDate:(NSDate *)endDate
{
    if ((self = [super initWithFinchItems:items])) {
        [self _finchSetStartDate:startDate];
        [self _finchSetEndDate:endDate];
    }
    return self;
}

- (void)_finchSetStartDate:(NSDate *)startDate { _finchStartDate = [startDate copy]; }
- (void)_finchSetEndDate:(NSDate *)endDate { _finchEndDate = [endDate copy]; }
- (NSDate *)startDate { return _finchStartDate; }
- (NSDate *)endDate { return _finchEndDate; }

- (id)copyWithZone:(NSZone *)zone
{
    return [[AVDateRangeMetadataGroup allocWithZone:zone] initWithFinchItems:self.items startDate:self.startDate endDate:self.endDate];
}

- (id)mutableCopyWithZone:(NSZone *)zone
{
    return [[AVMutableDateRangeMetadataGroup allocWithZone:zone] initWithFinchItems:self.items startDate:self.startDate endDate:self.endDate];
}
@end

@implementation AVMutableDateRangeMetadataGroup
- (void)setItems:(NSArray<AVMetadataItem *> *)items { [self _finchSetItems:items]; }
- (void)setStartDate:(NSDate *)startDate { [self _finchSetStartDate:startDate]; }
- (void)setEndDate:(NSDate *)endDate { [self _finchSetEndDate:endDate]; }
@end
