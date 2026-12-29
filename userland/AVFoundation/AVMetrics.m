/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What a player item tells of its playing: metric events, and the streams that carry them from
 * items to a subscriber. Finch's items send events for becoming ready, for changes of rate, for seeks
 * and for reaching the end (AVPlayer.m, AVPlayerItemLogs.m). The others are about HTTP Live Streaming,
 * downloads and content keys, which Finch's player hasn't got: they are values that can be archived
 * and subscribed to, and none is sent.
 */
#import "AVFPlaybackLog.h"
#import <objc/runtime.h>

@interface AVMetricEvent ()
+ (NSString *)_finchFields; /* a class's own: the key in archives, a colon, o(bject), d(ouble), i(nteger), b(ool), t(ime) or r(anges) */
@end

static NSSet<Class> *
archived_classes(void)
{
    return [NSSet setWithArray:@[ AVMetricEvent.class, AVMetricMediaRendition.class, NSArray.class, NSValue.class, NSNumber.class, NSString.class,
                                  NSURL.class, NSDate.class, NSError.class, NSDictionary.class ]];
}

@implementation AVMetricEvent {
    CMTime _mediaTime;
}
@synthesize mediaTime = _mediaTime;

+ (BOOL)supportsSecureCoding { return YES; }
+ (NSString *)_finchFields { return @"date:o mediaTime:t sessionID:o"; }

- (instancetype)init
{
    if ((self = [super init])) {
        _date = [NSDate date];
        _mediaTime = kCMTimeInvalid;
    }
    return self;
}

static void
each_field(Class class, void (^take)(NSString *key, unichar kind))
{
    for (; class != NSObject.class; class = class_getSuperclass(class)) {
        if (class != AVMetricEvent.class && [class methodForSelector:@selector(_finchFields)] == [class_getSuperclass(class) methodForSelector:@selector(_finchFields)])
            continue; /* (it has none of its own) */
        for (NSString *field in [[class _finchFields] componentsSeparatedByString:@" "])
            take([field substringToIndex:field.length - 2], [field characterAtIndex:field.length - 1]);
    }
}

- (void)encodeWithCoder:(NSCoder *)coder
{
    each_field(self.class, ^(NSString *key, unichar kind) {
        id value = [self valueForKey:key];
        if (kind == 'd')
            [coder encodeDouble:[value doubleValue] forKey:key];
        else if (kind == 'i')
            [coder encodeInteger:[value integerValue] forKey:key];
        else if (kind == 'b')
            [coder encodeBool:[value boolValue] forKey:key];
        else if (kind == 't')
            [coder encodeCMTime:[value CMTimeValue] forKey:key];
        else if (kind == 'r') { /* (as dictionaries: an archiver takes no structures) */
            NSMutableArray *ranges = value ? [NSMutableArray array] : nil;
            for (NSValue *range in value)
                [ranges addObject:(__bridge_transfer NSDictionary *)CMTimeRangeCopyAsDictionary(range.CMTimeRangeValue, NULL)];
            [coder encodeObject:ranges forKey:key];
        } else if (!value || [value conformsToProtocol:@protocol(NSSecureCoding)])
            [coder encodeObject:value forKey:key];
    });
}

- (instancetype)initWithCoder:(NSCoder *)coder
{
    if ((self = [super init])) {
        _mediaTime = kCMTimeInvalid;
        each_field(self.class, ^(NSString *key, unichar kind) {
            if (kind == 't') {
                self->_mediaTime = [coder decodeCMTimeForKey:key];
                return;
            }
            id value = kind == 'd' ? @([coder decodeDoubleForKey:key]) : kind == 'i' ? @([coder decodeIntegerForKey:key]) :
                       kind == 'b' ? @([coder decodeBoolForKey:key]) : [coder decodeObjectOfClasses:archived_classes() forKey:key];
            if (kind == 'r' && [value isKindOfClass:NSArray.class]) {
                NSMutableArray *ranges = [NSMutableArray array];
                for (id range in value)
                    if ([range isKindOfClass:NSDictionary.class])
                        [ranges addObject:[NSValue valueWithCMTimeRange:CMTimeRangeMakeFromDictionary((__bridge CFDictionaryRef)range)]];
                value = ranges;
            }
            if (value)
                [self setValue:value forKey:key]; /* (its instance variable: the properties can't be set) */
        });
    }
    return self;
}

+ (instancetype)_finchEventAt:(CMTime)time session:(NSString *)session values:(NSDictionary<NSString *, id> *)values
{
    AVMetricEvent *e = [self new];
    e->_mediaTime = time;
    e->_sessionID = [session copy];
    for (NSString *key in values)
        [e setValue:values[key] forKey:key];
    return e;
}

@end

#define EVENT(name, fields) \
    @implementation name \
    + (NSString *)_finchFields { return @fields; } \
    @end

EVENT(AVMetricErrorEvent, "didRecover:b error:o")
EVENT(AVMetricHLSPlaylistRequestEvent, "url:o isMultivariantPlaylist:b mediaType:o mediaResourceRequestEvent:o")
EVENT(AVMetricPlayerItemLikelyToKeepUpEvent, "variant:o timeTaken:d loadedTimeRanges:r")
EVENT(AVMetricPlayerItemInitialLikelyToKeepUpEvent, "playlistRequestEvents:o mediaSegmentRequestEvents:o contentKeyRequestEvents:o")
EVENT(AVMetricPlayerItemRateChangeEvent, "rate:d previousRate:d variant:o")
@implementation AVMetricPlayerItemStallEvent
@end
@implementation AVMetricPlayerItemSeekEvent
@end
EVENT(AVMetricPlayerItemSeekDidCompleteEvent, "didSeekInBuffer:b")
EVENT(AVMetricPlayerItemVariantSwitchEvent, "fromVariant:o toVariant:o didSucceed:b loadedTimeRanges:r videoRendition:o audioRendition:o subtitleRendition:o")
EVENT(AVMetricPlayerItemVariantSwitchStartEvent, "fromVariant:o toVariant:o loadedTimeRanges:r videoRendition:o audioRendition:o subtitleRendition:o")
EVENT(AVMetricPlayerItemPlaybackSummaryEvent, "errorEvent:o recoverableErrorCount:i stallCount:i variantSwitchCount:i playbackDuration:i "
      "mediaResourceRequestCount:i timeSpentRecoveringFromStall:d timeSpentInInitialStartup:d timeWeightedAverageBitrate:i timeWeightedPeakBitrate:i")
EVENT(AVMetricDownloadSummaryEvent, "errorEvent:o recoverableErrorCount:i mediaResourceRequestCount:i bytesDownloadedCount:i downloadDuration:d variants:o")

static void
encode_range(NSCoder *coder, NSRange range)
{
    [coder encodeInteger:(NSInteger)range.location forKey:@"byteRangeLocation"];
    [coder encodeInteger:(NSInteger)range.length forKey:@"byteRangeLength"];
}
static NSRange
decode_range(NSCoder *coder)
{
    return NSMakeRange((NSUInteger)[coder decodeIntegerForKey:@"byteRangeLocation"], (NSUInteger)[coder decodeIntegerForKey:@"byteRangeLength"]);
}

@implementation AVMetricMediaResourceRequestEvent
+ (NSString *)_finchFields
{
    return @"url:o serverAddress:o requestStartTime:o requestEndTime:o responseStartTime:o responseEndTime:o readFromCache:b errorEvent:o";
}
- (void)encodeWithCoder:(NSCoder *)coder
{
    [super encodeWithCoder:coder];
    encode_range(coder, _byteRange);
}
- (instancetype)initWithCoder:(NSCoder *)coder
{
    if ((self = [super initWithCoder:coder]))
        _byteRange = decode_range(coder);
    return self;
}
@end

@implementation AVMetricHLSMediaSegmentRequestEvent
+ (NSString *)_finchFields { return @"url:o isMapSegment:b mediaType:o indexFileURL:o segmentDuration:d mediaResourceRequestEvent:o"; }
- (void)encodeWithCoder:(NSCoder *)coder
{
    [super encodeWithCoder:coder];
    encode_range(coder, _byteRange);
}
- (instancetype)initWithCoder:(NSCoder *)coder
{
    if ((self = [super initWithCoder:coder]))
        _byteRange = decode_range(coder);
    return self;
}
@end

@implementation AVMetricMediaRendition
+ (BOOL)supportsSecureCoding { return YES; }
- (void)encodeWithCoder:(NSCoder *)coder
{
    [coder encodeObject:_stableID forKey:@"stableID"];
    [coder encodeObject:_URL forKey:@"renditionURL"];
}
- (instancetype)initWithCoder:(NSCoder *)coder
{
    if ((self = [super init])) {
        _stableID = [coder decodeObjectOfClass:NSString.class forKey:@"stableID"];
        _URL = [coder decodeObjectOfClass:NSURL.class forKey:@"renditionURL"];
    }
    return self;
}
@end

#pragma mark - Streams

@implementation AVMetricEventStream {
    __weak id<AVMetricEventStreamSubscriber> _fsubscriber;
    dispatch_queue_t _fqueue;
    NSMutableSet<Class> *_fclasses;
    BOOL _fall;
}

+ (instancetype)eventStream { return [self new]; }

- (instancetype)init
{
    if ((self = [super init]))
        _fclasses = [NSMutableSet set];
    return self;
}

- (BOOL)addPublisher:(id<AVMetricEventStreamPublisher>)publisher
{
    if (![(id)publisher isKindOfClass:AVPlayerItem.class])
        return NO;
    [(AVPlayerItem *)publisher _finchAddStream:self];
    return YES;
}

- (BOOL)setSubscriber:(id<AVMetricEventStreamSubscriber>)subscriber queue:(dispatch_queue_t)queue
{
    @synchronized(self) {
        _fsubscriber = subscriber;
        _fqueue = queue;
    }
    return YES;
}

/* (A class stands for its own events only, not for those of its subclasses, as on macOS.) */
- (void)subscribeToMetricEvent:(Class)metricEventClass { [self subscribeToMetricEvents:@[ metricEventClass ]]; }
- (void)subscribeToMetricEvents:(NSArray<Class> *)metricEventClasses
{
    @synchronized(self) {
        [_fclasses addObjectsFromArray:metricEventClasses];
    }
}
- (void)subscribeToAllMetricEvents
{
    @synchronized(self) {
        _fall = YES;
    }
}

- (void)_finchPublish:(AVMetricEvent *)event from:(AVPlayerItem *)item
{
    id<AVMetricEventStreamSubscriber> subscriber;
    dispatch_queue_t queue;
    @synchronized(self) {
        if (!_fall && ![_fclasses containsObject:event.class])
            return;
        subscriber = _fsubscriber;
        queue = _fqueue ?: dispatch_get_main_queue();
    }
    if (subscriber)
        dispatch_async(queue, ^{
            [subscriber publisher:item didReceiveEvent:event];
        });
}

@end
