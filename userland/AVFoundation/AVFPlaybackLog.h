/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* What was played of an item, as its access log and metric events tell it (AVPlayerItemLogs.m, AVMetrics.m). */
#import "AVFInternal.h"

/* How an asset came over a network: nil for one that didn't. */
@interface AVFTransfer : NSObject {
@public
    NSURL *url;
    NSString *address;   /* the server's, or nil */
    NSString *session;   /* the X-Playback-Session-Id */
    int64_t bytes;
    double seconds;      /* that the bytes took */
}
@end

@interface AVURLAsset (FinchTransfer)
- (AVFTransfer *)_finchTransfer;
@end

@interface AVMetricEvent (FinchEvents)
+ (instancetype)_finchEventAt:(CMTime)time session:(NSString *)session values:(NSDictionary<NSString *, id> *)values;
@end

@interface AVMetricEventStream (FinchEvents)
- (void)_finchPublish:(AVMetricEvent *)event from:(AVPlayerItem *)item;
@end

/* An item's: told by the player, on its queue; asked from any. */
@interface AVFPlaybackLog : NSObject
- (instancetype)initWithItem:(AVPlayerItem *)item;
- (void)addStream:(AVMetricEventStream *)stream;
/* The item can be played, that long after it was made. */
- (void)readyAfter:(double)seconds;
/* The clock starts at a rate, or (0) stops, at an item time. */
- (void)runsAt:(double)rate from:(CMTime)time;
/* The rate asked for, once it applies; the same one as before isn't told. */
- (void)rate:(double)rate at:(CMTime)time;
- (void)seeksFrom:(CMTime)from;
- (void)soughtTo:(CMTime)to;
- (void)endedAt:(CMTime)time;
/* It left its player. */
- (void)left;
- (AVPlayerItemAccessLog *)accessLogAt:(CMTime)now;
@end

@interface AVPlayerItem (FinchPlaybackLog)
- (AVFPlaybackLog *)_finchLog;
- (void)_finchAddStream:(AVMetricEventStream *)stream;
@end
