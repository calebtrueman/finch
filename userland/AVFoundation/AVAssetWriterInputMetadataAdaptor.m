/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Timed metadata groups to and from the samples of tracks (AVFTimedMetadata.m has their form). */
#import "AVFInternal.h"
#import <AVFoundation/AVAssetWriterInput.h>
#import <objc/runtime.h>

@interface AVAssetWriterInput (FinchMetadataAdaptor)
- (AVAssetWriter *)_finchWriter;
- (BOOL)_finchFinished;
@end

@interface AVAssetWriter (FinchMetadataAdaptor)
- (BOOL)_finchHasSession;
@end

static const void *AVFMetadataAdaptorKey = &AVFMetadataAdaptorKey;

@implementation AVAssetWriterInputMetadataAdaptor {
    AVAssetWriterInput *_finchInput;
}

+ (instancetype)assetWriterInputMetadataAdaptorWithAssetWriterInput:(AVAssetWriterInput *)input
{
    return [[self alloc] initWithAssetWriterInput:input];
}

- (instancetype)initWithAssetWriterInput:(AVAssetWriterInput *)input
{
    NSString *problem = !input ? @"invalid parameter not satisfying: input != nil"
        : ![input.mediaType isEqualToString:AVMediaTypeMetadata] ? @"invalid parameter not satisfying: [[input mediaType] isEqual:AVMediaTypeMetadata]"
        : !input.sourceFormatHint ? @"Cannot create a new metadata adaptor with an asset writer that does not carry a source format hint"
        : [objc_getAssociatedObject(input, AVFMetadataAdaptorKey) nonretainedObjectValue]
            ? @"Cannot create a new metadata adaptor with an asset writer input that is already attached to a metadata adaptor" : nil;
    if (problem)
        [NSException raise:NSInvalidArgumentException format:@"*** -[AVAssetWriterInputMetadataAdaptor initWithAssetWriterInput:] %@", problem];
    if ([input _finchWriter] && [input _finchWriter].status != AVAssetWriterStatusUnknown)
        [NSException raise:NSInternalInconsistencyException
                    format:@"*** -[AVAssetWriterInputMetadataAdaptor initWithAssetWriterInput:] Cannot create a new metadata adaptor with an asset writer input that has already started writing"];
    if ((self = [super init])) {
        _finchInput = input;
        objc_setAssociatedObject(input, AVFMetadataAdaptorKey, [NSValue valueWithNonretainedObject:self], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return self;
}

- (void)dealloc
{
    NSValue *existing = objc_getAssociatedObject(_finchInput, AVFMetadataAdaptorKey);
    if (existing.nonretainedObjectValue == self)
        objc_setAssociatedObject(_finchInput, AVFMetadataAdaptorKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

- (AVAssetWriterInput *)assetWriterInput { return _finchInput; }

- (BOOL)appendTimedMetadataGroup:(AVTimedMetadataGroup *)group
{
    static NSString *const name = @"*** -[AVAssetWriterInputMetadataAdaptor appendTimedMetadataGroup:]";
    if (!group)
        [NSException raise:NSInvalidArgumentException format:@"%@ invalid parameter not satisfying: group != nil", name];
    CMTimeRange range = group.timeRange;
    if (!CMTIME_IS_NUMERIC(range.start))
        [NSException raise:NSInvalidArgumentException format:@"%@ invalid parameter not satisfying: CMTIME_IS_NUMERIC([group timeRange].start)", name];
    AVAssetWriter *writer = [_finchInput _finchWriter];
    if (!writer || writer.status == AVAssetWriterStatusUnknown)
        [NSException raise:NSInternalInconsistencyException
                    format:@"%@ Cannot invoke method before the attached asset writer input has been added to an asset writer and -startWriting has been called on that asset writer", name];
    if (writer.status != AVAssetWriterStatusWriting || [_finchInput _finchFinished])
        return NO;
    if (!_finchInput.readyForMoreMediaData)
        [NSException raise:NSInternalInconsistencyException format:@"%@ A timed metadata group cannot be appended when readyForMoreMediaData is NO.", name];
    CMFormatDescriptionRef description = _finchInput.sourceFormatHint;
    NSString *problem = nil;
    if (![writer _finchHasSession])
        [NSException raise:NSInternalInconsistencyException
                    format:@"%@ Cannot write to file timed metadata group %p: Must start a session (using -[AVAssetWriter startSessionAtSourceTime:) first", name, group];
    NSData *bytes = AVFTimedMetadataBytes(group, description, &problem);
    if (!bytes)
        [NSException raise:NSInvalidArgumentException format:@"%@ Cannot write to file timed metadata group %p: %@", name, group, problem];
    CMBlockBufferRef block = NULL;
    CMSampleBufferRef sample = NULL;
    size_t size = bytes.length;
    CMSampleTimingInfo timing = {CMTIME_IS_NUMERIC(range.duration) ? range.duration : kCMTimeInvalid, range.start, kCMTimeInvalid};
    OSStatus err = CMBlockBufferCreateWithMemoryBlock(NULL, NULL, size, NULL, NULL, 0, size, kCMBlockBufferAssureMemoryNowFlag, &block);
    if (!err)
        err = CMBlockBufferReplaceDataBytes(bytes.bytes, block, 0, size);
    if (!err)
        err = CMSampleBufferCreateReady(NULL, block, description, 1, 1, &timing, 1, &size, &sample);
    BOOL ok = !err && [_finchInput appendSampleBuffer:sample];
    if (sample)
        CFRelease(sample);
    if (block)
        CFRelease(block);
    return ok;
}
@end

@implementation AVAssetReaderOutputMetadataAdaptor {
    AVAssetReaderTrackOutput *_finchOutput;
}

+ (instancetype)assetReaderOutputMetadataAdaptorWithAssetReaderTrackOutput:(AVAssetReaderTrackOutput *)trackOutput
{
    return [[self alloc] initWithAssetReaderTrackOutput:trackOutput];
}

- (instancetype)initWithAssetReaderTrackOutput:(AVAssetReaderTrackOutput *)trackOutput
{
    NSString *problem = !trackOutput ? @"trackOutput != nil"
                        : ![trackOutput.mediaType isEqualToString:AVMediaTypeMetadata] ? @"[[trackOutput mediaType] isEqualToString:AVMediaTypeMetadata]" : nil;
    if (problem)
        [NSException raise:NSInvalidArgumentException
                    format:@"*** -[AVAssetReaderOutputMetadataAdaptor initWithAssetReaderTrackOutput:] invalid parameter not satisfying: %@", problem];
    if ((self = [super init]))
        _finchOutput = trackOutput;
    return self;
}

- (AVAssetReaderTrackOutput *)assetReaderTrackOutput { return _finchOutput; }

- (AVTimedMetadataGroup *)nextTimedMetadataGroup
{
    AVTimedMetadataGroup *group = nil;
    CMSampleBufferRef sample;
    /* (markers have no group) */
    while (!group && (sample = [_finchOutput copyNextSampleBuffer])) {
        group = [[AVTimedMetadataGroup alloc] initWithSampleBuffer:sample];
        CFRelease(sample);
    }
    return group;
}
@end
