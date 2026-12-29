/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Captions through asset writers and readers: closed captions are written (CEA-608, in movies and Scenarist's files) and
 * iTunes Timed Text; closed captions and WebVTT are read.
 */
#import "AVFClosedCaptions.h"
#import <objc/runtime.h>

@interface AVAssetWriterInput (FinchCaptionAdaptor)
- (AVAssetWriter *)_finchWriter;
- (BOOL)_finchFinished;
- (void)_finchWhenEnding:(dispatch_block_t)block;
@end

@interface AVAssetWriter (FinchCaptionAdaptor)
- (void)_finchFailWithError:(NSError *)error;
- (BOOL)_finchTimedText;
- (void)_finchAddTimedText:(AVCaption *)caption;
@end

@interface AVAssetReaderOutput (FinchCaptionAdaptor)
- (AVAssetReader *)_finchReader;
@end

@interface AVAssetReader (FinchCaptionAdaptor)
- (void)_finchFailWithError:(NSError *)error;
@end

extern NSString *const AVErrorExceptionKey;

static const void *AVFCaptionAdaptorKey = &AVFCaptionAdaptorKey;

@implementation AVAssetWriterInputCaptionAdaptor {
    AVAssetWriterInput *_finchInput;
    AVFCaptionEncoder *_encoder;
    AVCaption *_last;          /* the caption that starts last */
    AVCaptionGroup *_lastGroup;
}

+ (instancetype)assetWriterInputCaptionAdaptorWithAssetWriterInput:(AVAssetWriterInput *)input
{
    return [[self alloc] initWithAssetWriterInput:input];
}

- (instancetype)initWithAssetWriterInput:(AVAssetWriterInput *)input
{
    NSString *problem = !input ? @"invalid parameter not satisfying: input != nil"
        : !([input.mediaType isEqualToString:AVMediaTypeClosedCaption] || [input.mediaType isEqualToString:AVMediaTypeText])
            ? @"Cannot create a new caption adaptor with an unsupported media type"
        : [objc_getAssociatedObject(input, AVFCaptionAdaptorKey) nonretainedObjectValue]
            ? @"Cannot create a new caption adaptor with an asset writer input that is already attached to a caption adaptor" : nil;
    if (problem)
        [NSException raise:NSInvalidArgumentException format:@"*** -[AVAssetWriterInputCaptionAdaptor initWithAssetWriterInput:] %@", problem];
    if (input._finchWriter && input._finchWriter.status != AVAssetWriterStatusUnknown)
        [NSException raise:NSInternalInconsistencyException
                    format:@"*** -[AVAssetWriterInputCaptionAdaptor initWithAssetWriterInput:] Cannot create a new caption adaptor with an asset writer input that has already started writing"];
    if ((self = [super init])) {
        _finchInput = input;
        _encoder = [AVFCaptionEncoder new];
        objc_setAssociatedObject(input, AVFCaptionAdaptorKey, [NSValue valueWithNonretainedObject:self], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        AVFCaptionEncoder *encoder = _encoder;
        __weak AVAssetWriterInput *weakInput = input;
        [input _finchWhenEnding:^{
            AVAssetWriterInput *ending = weakInput;
            for (AVFCaptionRun *run in ending ? [encoder finish] : @[])
                if (![AVAssetWriterInputCaptionAdaptor _finchAppend:run to:ending])
                    break;
        }];
    }
    return self;
}

- (void)dealloc
{
    NSValue *existing = objc_getAssociatedObject(_finchInput, AVFCaptionAdaptorKey);
    if (existing.nonretainedObjectValue == self)
        objc_setAssociatedObject(_finchInput, AVFCaptionAdaptorKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

- (AVAssetWriterInput *)assetWriterInput { return _finchInput; }

+ (BOOL)_finchAppend:(AVFCaptionRun *)run to:(AVAssetWriterInput *)input
{
    static CMFormatDescriptionRef format;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ CMFormatDescriptionCreate(NULL, kCMMediaType_ClosedCaption, kCMClosedCaptionFormatType_CEA608, NULL, &format); });
    NSData *bytes = run.sampleData;
    size_t size = bytes.length;
    CMSampleTimingInfo timing = {CMTimeMake((int64_t)run->words.length / 2 * AVFCaptionFrame, AVFCaptionScale), CMTimeMake(run->frame * AVFCaptionFrame, AVFCaptionScale), kCMTimeInvalid};
    CMBlockBufferRef block = NULL;
    CMSampleBufferRef sample = NULL;
    OSStatus err = CMBlockBufferCreateWithMemoryBlock(NULL, NULL, size, NULL, NULL, 0, size, kCMBlockBufferAssureMemoryNowFlag, &block);
    if (!err)
        err = CMBlockBufferReplaceDataBytes(bytes.bytes, block, 0, size);
    if (!err)
        err = CMSampleBufferCreateReady(NULL, block, format, 1, 1, &timing, 1, &size, &sample);
    BOOL ok = !err && [input appendSampleBuffer:sample];
    if (sample)
        CFRelease(sample);
    if (block)
        CFRelease(block);
    return ok;
}

/* Whether something can be appended now; what never can is an exception, and the writer has failed. */
- (BOOL)_finchReadyFor:(NSString *)method called:(NSString *)thing problem:(NSString *)problem
{
    NSString *name = [NSString stringWithFormat:@"*** -[AVAssetWriterInputCaptionAdaptor %@]", method];
    AVAssetWriter *writer = _finchInput._finchWriter;
    if (!writer || writer.status == AVAssetWriterStatusUnknown)
        [NSException raise:NSInternalInconsistencyException format:@"%@ Cannot append %@: Must start a session (using -[AVAssetWriter startSessionAtSourceTime:) first", name, thing];
    if (writer.status != AVAssetWriterStatusWriting || _finchInput._finchFinished)
        return NO;
    if (!_finchInput.readyForMoreMediaData)
        [NSException raise:NSInternalInconsistencyException format:@"%@ Cannot append %@: readyForMoreMediaData is NO.", name, thing];
    if (problem) {
        [writer _finchFailWithError:[NSError errorWithDomain:AVFoundationErrorDomain code:-11999 userInfo:@{AVErrorExceptionKey : problem, NSLocalizedDescriptionKey : @"The operation could not be completed",
                                                                                                    NSLocalizedFailureReasonErrorKey : @"The application encountered a programming error."}]];
        [NSException raise:NSInvalidArgumentException format:@"%@ Cannot append %@: %@", name, thing, problem];
    }
    return YES;
}

- (BOOL)_finchEncode:(AVCaption *)caption
{
    if (_finchInput._finchWriter._finchTimedText) { /* (written in one, at the end) */
        [_finchInput._finchWriter _finchAddTimedText:[caption copy]];
        return YES;
    }
    OSStatus status = noErr;
    NSArray<AVFCaptionRun *> *runs = nil;
    if ([_finchInput.mediaType isEqualToString:AVMediaTypeClosedCaption])
        runs = [_encoder add:caption error:&status];
    else
        status = -12780; /* (no movie has text made of captions) */
    if (!runs) {
        [_finchInput._finchWriter _finchFailWithError:AVFError(AVErrorUnknown, [NSError errorWithDomain:NSOSStatusErrorDomain code:status userInfo:nil])];
        return NO;
    }
    for (AVFCaptionRun *run in runs)
        if (![self.class _finchAppend:run to:_finchInput])
            return NO;
    return YES;
}

- (BOOL)appendCaption:(AVCaption *)caption
{
    if (!caption)
        [NSException raise:NSInvalidArgumentException format:@"*** -[AVAssetWriterInputCaptionAdaptor appendCaption:] invalid parameter not satisfying: caption != nil"];
    CMTime start = caption.timeRange.start;
    NSString *problem = _lastGroup && CMTimeCompare(start, CMTimeRangeGetEnd(_lastGroup.timeRange)) < 0 ? @"Caption cannot occur previous previous group"
                        : _last && CMTimeCompare(start, _last.timeRange.start) < 0 ? @"Caption times must be non-decreasing" : nil;
    if (![self _finchReadyFor:@"appendCaption:" called:@"caption" problem:problem])
        return NO;
    _last = caption;
    return [self _finchEncode:caption];
}

- (BOOL)appendCaptionGroup:(AVCaptionGroup *)captionGroup
{
    if (!captionGroup)
        [NSException raise:NSInvalidArgumentException format:@"*** -[AVAssetWriterInputCaptionAdaptor appendCaptionGroup:] invalid parameter not satisfying: captionGroup != nil"];
    CMTime start = captionGroup.timeRange.start;
    NSString *problem = _lastGroup && CMTimeCompare(start, CMTimeRangeGetEnd(_lastGroup.timeRange)) != 0 ? @"Caption group times must be contiguous"
                        : _last && CMTimeCompare(start, CMTimeRangeGetEnd(_last.timeRange)) < 0 ? @"Caption group cannot occur before previous caption" : nil;
    if (![self _finchReadyFor:@"appendCaptionGroup:" called:@"caption group" problem:problem])
        return NO;
    _lastGroup = captionGroup;
    _last = nil;
    for (AVCaption *caption in captionGroup.captions) /* (the others came with groups before) */
        if (CMTimeCompare(caption.timeRange.start, start) == 0 && ![self _finchEncode:caption])
            return NO;
    return YES;
}
@end

@implementation AVAssetReaderOutputCaptionAdaptor {
    AVAssetReaderTrackOutput *_finchOutput;
    NSArray<AVCaptionGroup *> *_groups; /* a whole track of closed captions: how long one lasts is found further on */
    NSUInteger _next;
    CMFormatDescriptionRef _styled;
    NSDictionary *_styles;
    __weak id<AVAssetReaderCaptionValidationHandling> _delegate;
}
- (id<AVAssetReaderCaptionValidationHandling>)validationDelegate { return _delegate; }
- (void)setValidationDelegate:(id<AVAssetReaderCaptionValidationHandling>)delegate { _delegate = delegate; }

+ (instancetype)assetReaderOutputCaptionAdaptorWithAssetReaderTrackOutput:(AVAssetReaderTrackOutput *)trackOutput
{
    return [[self alloc] initWithAssetReaderTrackOutput:trackOutput];
}

- (instancetype)initWithAssetReaderTrackOutput:(AVAssetReaderTrackOutput *)trackOutput
{
    NSString *type = trackOutput.mediaType;
    NSString *problem = !trackOutput ? @"invalid parameter not satisfying: trackOutput != nil"
        : !([type isEqualToString:AVMediaTypeClosedCaption] || [type isEqualToString:AVMediaTypeText]) ? @"Cannot create a new caption adaptor with an unsupported media type" : nil;
    if (problem)
        [NSException raise:NSInvalidArgumentException format:@"*** -[AVAssetReaderOutputCaptionAdaptor initWithAssetReaderTrackOutput:] %@", problem];
    if ((self = [super init]))
        _finchOutput = trackOutput;
    return self;
}

- (AVAssetReaderTrackOutput *)assetReaderTrackOutput { return _finchOutput; }

static NSData *
bytes_of(CMSampleBufferRef sample)
{
    CMBlockBufferRef block = CMSampleBufferGetDataBuffer(sample);
    NSMutableData *bytes = [NSMutableData dataWithLength:block ? CMBlockBufferGetDataLength(block) : 0];
    return bytes.length && CMBlockBufferCopyDataBytes(block, 0, bytes.length, bytes.mutableBytes) ? nil : bytes;
}

/* (the header, in the format's vttC box, holds the style sheets) */
- (NSDictionary *)_finchStylesOf:(CMFormatDescriptionRef)format
{
    if (!_styled || !CMFormatDescriptionEqual(_styled, format)) {
        if (_styled)
            CFRelease(_styled);
        _styled = (CMFormatDescriptionRef)CFRetain(format);
        NSDictionary *atoms = (__bridge NSDictionary *)CMFormatDescriptionGetExtension(format, kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms);
        id header = atoms[@"vttC"];
        if ([header isKindOfClass:[NSArray class]])
            header = [header firstObject];
        _styles = AVFWebVTTStyles([header isKindOfClass:[NSData class]] ? [[NSString alloc] initWithData:header encoding:NSUTF8StringEncoding] : nil);
    }
    return _styles;
}

- (void)dealloc
{
    if (_styled)
        CFRelease(_styled);
}

- (AVCaptionGroup *)nextCaptionGroup
{
    CMSampleBufferRef sample;
    if ([_finchOutput.mediaType isEqualToString:AVMediaTypeClosedCaption]) {
        if (!_groups) {
            AVFCaptionDecoder *decoder = [AVFCaptionDecoder new];
            while ((sample = [_finchOutput copyNextSampleBuffer])) {
                if (CMSampleBufferGetNumSamples(sample))
                    [decoder addSampleData:bytes_of(sample) at:CMTimeMaximum(_finchOutput.track.timeRange.start, CMSampleBufferGetOutputPresentationTimeStamp(sample))];
                CFRelease(sample);
            }
            CMTimeRange whole = _finchOutput.track.timeRange;
            _groups = [decoder groupsFrom:whole.start to:CMTimeRangeGetEnd(whole)];
        }
        return _next < _groups.count ? _groups[_next++] : nil;
    }
    while ((sample = [_finchOutput copyNextSampleBuffer])) {
        AVCaptionGroup *group = nil;
        CMFormatDescriptionRef format = CMSampleBufferGetFormatDescription(sample);
        NSData *bytes = CMSampleBufferGetNumSamples(sample) ? bytes_of(sample) : nil;
        BOOL failed = NO;
        if (bytes.length && format && CMFormatDescriptionGetMediaSubType(format) == kCMSubtitleFormatType_WebVTT)
            group = AVFWebVTTGroup(bytes, [self _finchStylesOf:format], CMTimeRangeMake(CMSampleBufferGetOutputPresentationTimeStamp(sample), CMSampleBufferGetDuration(sample)), _finchOutput.track.timeRange.start, &failed);
        CFRelease(sample);
        if (failed)
            [_finchOutput._finchReader _finchFailWithError:AVFError(AVErrorUnknown, [NSError errorWithDomain:NSOSStatusErrorDomain code:-12891 userInfo:nil])];
        if (group || failed)
            return group;
    }
    return nil;
}

- (NSArray<AVCaption *> *)captionsNotPresentInPreviousGroupsInCaptionGroup:(AVCaptionGroup *)captionGroup
{
    NSMutableArray *fresh = [NSMutableArray array];
    for (AVCaption *caption in captionGroup.captions)
        if (CMTimeCompare(caption.timeRange.start, captionGroup.timeRange.start) == 0)
            [fresh addObject:caption];
    return fresh;
}
@end
