/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* What a player, its items, their interstitial schedules and their integrated timelines tell each other. */
#import "AVFInternal.h"

@interface AVPlayer (FinchTimeline)
/* Told when the clock passes the time that next gives (after a time, the way the clock goes; infinite for none), and, if it asks for them, of jumps, starts and stops. */
- (id)_finchObserveTimes:(double (^)(double after, BOOL forward))next jumps:(BOOL)jumps queue:(dispatch_queue_t)queue usingBlock:(void (^)(CMTime time))block;
- (void)_finchAwaitObservers;
@end

@interface AVPlayerItem (FinchTimeline)
- (AVPlayer *)_finchPlayer;
/* The events with this item as their primary one, as given; kept until the item leaves its player. */
@property (setter=_finchSetSchedule:, copy) NSArray<AVPlayerInterstitialEvent *> *_finchSchedule;
@end

@interface AVPlayerItemIntegratedTimeline (FinchTimeline)
- (instancetype)_initWithFinchItem:(AVPlayerItem *)item;
- (void)_finchLayOut;        /* the item is ready, or has another schedule */
- (void)_finchPlayerChanged;
- (void)_finchJumped;
@end

/* The monitors of a player hear of another schedule. */
void AVFTellInterstitialMonitors(AVPlayer *player);
