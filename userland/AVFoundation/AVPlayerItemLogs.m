/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What was played of an item. The access log is for media that came over a network, as on macOS: a
 * first entry with the transfer when the item is ready, and another for each seek; an entry counts the
 * media time played since. A film that is one file is one "segment". The metric events are told for
 * any item. The error log is HTTP Live Streaming's, which Finch's player hasn't got: items have none, as on
 * macOS for other media, and its classes are here because programs name them.
 */
#import "AVFPlaybackLog.h"

@implementation AVFTransfer
@end

/* (the W3C's extended log file format) */
static NSDateFormatter *
log_dates(void)
{
    NSDateFormatter *when = [NSDateFormatter new];
    when.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    when.dateFormat = @"yyyy/MM/dd HH:mm:ss.SSS";
    return when;
}
static NSString *
log_header(void)
{
    return [NSString stringWithFormat:@"#Version: 1.0\n#Software: AVFoundation (Finch)\n#Date: %@\n", [log_dates() stringFromDate:[NSDate date]]];
}

@interface AVPlayerItemAccessLogEvent () {
@public
    NSString *_uri, *_address, *_session;
    NSDate *_start;
    double _offset, _watched, _downloaded, _observed, _indicated, _startup;
    int64_t _bytes;
}
@end

@implementation AVPlayerItemAccessLogEvent
- (id)copyWithZone:(NSZone *)zone
{
    AVPlayerItemAccessLogEvent *c = [self.class allocWithZone:zone];
    c->_uri = _uri; c->_address = _address; c->_session = _session; c->_start = _start;
    c->_offset = _offset; c->_watched = _watched; c->_downloaded = _downloaded;
    c->_observed = _observed; c->_indicated = _indicated; c->_startup = _startup; c->_bytes = _bytes;
    return c;
}
- (NSInteger)numberOfSegmentsDownloaded { return 1; }
- (NSInteger)numberOfMediaRequests { return 1; }
- (NSDate *)playbackStartDate { return _start; }
- (NSString *)URI { return _uri; }
- (NSString *)serverAddress { return _address; }
- (NSInteger)numberOfServerAddressChanges { return 0; }
- (NSString *)playbackSessionID { return _session; }
- (NSTimeInterval)playbackStartOffset { return _offset; }
- (NSTimeInterval)segmentsDownloadedDuration { return _downloaded; }
- (NSTimeInterval)durationWatched { return _watched; }
- (NSInteger)numberOfStalls { return _offset < 0 ? -1 : 0; } /* (all of it is there before it plays; unknown until it does) */
- (long long)numberOfBytesTransferred { return _bytes; }
- (NSTimeInterval)transferDuration { return -1; }
- (double)observedBitrate { return _observed; }
- (double)indicatedBitrate { return _indicated; }
- (double)indicatedAverageBitrate { return -1; }
- (double)averageVideoBitrate { return -1; }
- (double)averageAudioBitrate { return -1; }
- (NSInteger)numberOfDroppedVideoFrames { return _offset < 0 ? -1 : 0; }
- (NSTimeInterval)startupTime { return _startup; }
- (NSInteger)downloadOverdue { return -1; }
- (double)observedMaxBitrate { return -1; }
- (double)observedMinBitrate { return -1; }
- (double)observedBitrateStandardDeviation { return -1; }
- (NSString *)playbackType { return @"FILE"; }
- (NSInteger)mediaRequestsWWAN { return 0; }
- (double)switchBitrate { return -1; }

/* A line of the extended log: unknown values are "-". */
- (NSString *)line
{
    NSString *(^number)(double) = ^(double v) { return v < 0 ? @"-" : [NSString stringWithFormat:@"%.3f", v]; };
    return [@[ [log_dates() stringFromDate:_start], _uri ?: @"-", _session ?: @"-", _address ?: @"-", @"0", @"1", number(_downloaded), number(_offset), number(_watched),
               @(_bytes), number(_observed), number(_indicated), @"0", @"0", number(_startup), @"-", @"-", @"-", @"-", @"-", @"FILE", @"0", @"-" ] componentsJoinedByString:@" "];
}
@end

@interface AVPlayerItemAccessLog () {
@public
    NSArray<AVPlayerItemAccessLogEvent *> *_entries;
}
@end

@implementation AVPlayerItemAccessLog
- (id)copyWithZone:(NSZone *)zone
{
    AVPlayerItemAccessLog *c = [self.class allocWithZone:zone];
    c->_entries = _entries;
    return c;
}
- (NSArray<AVPlayerItemAccessLogEvent *> *)events { return _entries; }
- (NSStringEncoding)extendedLogDataStringEncoding { return NSUTF8StringEncoding; }
- (NSData *)extendedLogData
{
    NSMutableString *text = [NSMutableString stringWithFormat:@"%@#Fields: date time uri cs-guid s-ip s-ip-changes sc-count c-duration-downloaded c-start-time c-duration-watched bytes c-observed-bitrate "
        "sc-indicated-bitrate c-stalls c-frames-dropped c-startup-time c-overdue c-reason c-observed-min-bitrate c-observed-max-bitrate "
        "c-observed-bitrate-sd s-playback-type sc-wwan-count c-switch-bitrate\n", log_header()];
    for (AVPlayerItemAccessLogEvent *e in _entries)
        [text appendFormat:@"%@\n", [e line]];
    return [text dataUsingEncoding:NSUTF8StringEncoding];
}
@end

@interface AVPlayerItemErrorLogEvent () {
@public
    NSDate *_when;
    NSString *_uri, *_address, *_session;
    NSError *_error;
    NSDictionary<NSString *, NSString *> *_headers;
}
@end

@implementation AVPlayerItemErrorLogEvent
- (id)copyWithZone:(NSZone *)zone
{
    AVPlayerItemErrorLogEvent *c = [self.class allocWithZone:zone];
    c->_when = _when; c->_uri = _uri; c->_address = _address; c->_session = _session; c->_error = _error; c->_headers = _headers;
    return c;
}
- (NSDate *)date { return _when; }
- (NSString *)URI { return _uri; }
- (NSString *)serverAddress { return _address; }
- (NSString *)playbackSessionID { return _session; }
- (NSInteger)errorStatusCode { return _error.code; }
- (NSString *)errorDomain { return _error.domain ?: @""; }
- (NSString *)errorComment { return _error.localizedDescription; }
- (NSDictionary<NSString *, NSString *> *)allHTTPResponseHeaderFields { return _headers; }
@end

@interface AVPlayerItemErrorLog () {
@public
    NSArray<AVPlayerItemErrorLogEvent *> *_entries;
}
@end

@implementation AVPlayerItemErrorLog
- (id)copyWithZone:(NSZone *)zone
{
    AVPlayerItemErrorLog *c = [self.class allocWithZone:zone];
    c->_entries = _entries;
    return c;
}
- (NSArray<AVPlayerItemErrorLogEvent *> *)events { return _entries ?: @[]; }
- (NSStringEncoding)extendedLogDataStringEncoding { return NSUTF8StringEncoding; }
- (NSData *)extendedLogData
{
    NSMutableString *text = [NSMutableString stringWithFormat:@"%@#Fields: date time uri cs-guid s-ip status domain comment\n", log_header()];
    for (AVPlayerItemErrorLogEvent *e in _entries)
        [text appendFormat:@"%@ %@ %@ %@ %ld %@ %@\n", [log_dates() stringFromDate:e->_when], e.URI ?: @"-", e.playbackSessionID ?: @"-",
            e.serverAddress ?: @"-", e.errorStatusCode, e.errorDomain, e.errorComment ?: @"-"];
    return [text dataUsingEncoding:NSUTF8StringEncoding];
}
@end

@implementation AVFPlaybackLog {
    __weak AVPlayerItem *_item;
    NSHashTable<AVMetricEventStream *> *_streams;
    AVFTransfer *_transfer;
    NSMutableArray<AVPlayerItemAccessLogEvent *> *_entries;
    CMTime _from;          /* where the clock started, or invalid: it doesn't run */
    double _rate;          /* told last */
    double _watched, _startup;
    BOOL _ready;
}

- (instancetype)initWithItem:(AVPlayerItem *)item
{
    if ((self = [super init])) {
        _item = item;
        _streams = [NSHashTable weakObjectsHashTable];
        _entries = [NSMutableArray array];
        _from = kCMTimeInvalid;
    }
    return self;
}

- (void)addStream:(AVMetricEventStream *)stream
{
    @synchronized(self) {
        [_streams addObject:stream];
    }
}

- (void)tell:(Class)class at:(CMTime)time values:(NSDictionary *)values
{
    AVPlayerItem *item = _item;
    NSArray<AVMetricEventStream *> *streams;
    @synchronized(self) {
        streams = _streams.allObjects;
    }
    if (!item || !streams.count)
        return;
    AVMetricEvent *event = [class _finchEventAt:time session:_transfer ? _transfer->session : nil values:values];
    for (AVMetricEventStream *stream in streams)
        [stream _finchPublish:event from:item];
}

- (void)addEntry
{
    if (!_transfer)
        return;
    AVPlayerItemAccessLogEvent *e = [AVPlayerItemAccessLogEvent alloc];
    double duration = CMTimeGetSeconds(_item.asset.duration);
    e->_uri = _transfer->url.absoluteString;
    e->_address = _transfer->address;
    e->_session = _transfer->session;
    e->_start = [NSDate date];
    e->_offset = e->_watched = e->_startup = -1; /* (until it plays) */
    e->_indicated = duration > 0 ? _transfer->bytes * 8 / duration : -1;
    @synchronized(self) {
        if (!_entries.count) {
            e->_downloaded = duration > 0 ? duration : 0;
            e->_bytes = _transfer->bytes;
            e->_observed = _transfer->seconds > 0 ? _transfer->bytes * 8 / _transfer->seconds : 0;
            e->_startup = _startup;
        }
        [_entries addObject:e];
    }
}

- (void)notify
{
    AVPlayerItem *item = _item;
    if (_transfer && item)
        dispatch_async(dispatch_get_main_queue(), ^{
            [NSNotificationCenter.defaultCenter postNotificationName:AVPlayerItemNewAccessLogEntryNotification object:item];
        });
}

- (void)readyAfter:(double)seconds
{
    AVPlayerItem *item = _item;
    if (_ready)
        return;
    _ready = YES;
    _startup = seconds;
    if ([item.asset isKindOfClass:AVURLAsset.class])
        _transfer = [(AVURLAsset *)item.asset _finchTransfer];
    [self addEntry];
    [self tell:AVMetricPlayerItemLikelyToKeepUpEvent.class at:item.currentTime values:@{ @"timeTaken" : @(seconds), @"loadedTimeRanges" : item.loadedTimeRanges ?: @[] }];
}

- (void)runsAt:(double)rate from:(CMTime)time
{
    @synchronized(self) {
        AVPlayerItemAccessLogEvent *e = _entries.lastObject;
        if (CMTIME_IS_VALID(_from)) {
            double played = fabs(CMTimeGetSeconds(CMTimeSubtract(time, _from)));
            _watched += played;
            if (e)
                e->_watched += played;
        }
        _from = rate != 0 ? time : kCMTimeInvalid;
        if (rate != 0 && e && e->_offset < 0) {
            e->_offset = CMTimeGetSeconds(time);
            e->_watched = 0;
        }
    }
}

- (void)rate:(double)rate at:(CMTime)time
{
    if (rate == _rate || !_ready)
        return;
    double before = _rate;
    _rate = rate;
    [self tell:AVMetricPlayerItemRateChangeEvent.class at:time values:@{ @"rate" : @(rate), @"previousRate" : @(before) }];
    [self notify];
}

- (void)seeksFrom:(CMTime)from
{
    if (_ready)
        [self tell:AVMetricPlayerItemSeekEvent.class at:from values:@{ @"rate" : @0, @"previousRate" : @(_rate) }];
}

- (void)soughtTo:(CMTime)to
{
    if (!_ready)
        return;
    [self rate:0 at:to];
    [self tell:AVMetricPlayerItemSeekDidCompleteEvent.class at:to values:@{ @"rate" : @0, @"previousRate" : @0, @"didSeekInBuffer" : @NO }];
    [self addEntry];
    [self notify];
}

- (void)endedAt:(CMTime)time
{
    double duration = CMTimeGetSeconds(_item.asset.duration), rate = _transfer && duration > 0 ? _transfer->bytes / duration : 0;
    AVAsset *asset = _item.asset;
    if (!_transfer && duration > 0 && [asset isKindOfClass:AVURLAsset.class]) {
        NSNumber *size = nil;
        [((AVURLAsset *)asset).URL getResourceValue:&size forKey:NSURLFileSizeKey error:NULL];
        rate = size.doubleValue / duration;
    }
    [self tell:AVMetricPlayerItemPlaybackSummaryEvent.class at:time values:@{ /* (macOS counts bytes a second here) */
        @"playbackDuration" : @((NSInteger)_watched), @"timeSpentInInitialStartup" : @(_startup),
        @"timeWeightedAverageBitrate" : @((NSInteger)rate), @"timeWeightedPeakBitrate" : @((NSInteger)rate) }];
}

- (void)left
{
    _rate = 0;
    [self addEntry];
}

- (AVPlayerItemAccessLog *)accessLogAt:(CMTime)now
{
    @synchronized(self) {
        if (!_entries.count)
            return nil;
        AVPlayerItemAccessLog *log = [AVPlayerItemAccessLog alloc];
        NSMutableArray *entries = [[NSMutableArray alloc] initWithArray:_entries copyItems:YES];
        AVPlayerItemAccessLogEvent *last = entries.lastObject;
        if (CMTIME_IS_VALID(_from))
            last->_watched += fabs(CMTimeGetSeconds(CMTimeSubtract(now, _from)));
        log->_entries = entries;
        return log;
    }
}

@end
