/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* The sound of an AVPlayer's item, from a time on, played through an audio queue. */
#import <AVFoundation/AVFoundation.h>

/* Whether there is an audio device (one with a UID, or the default). */
BOOL AVFHasSoundDevice(NSString *uid);

@interface AVFPlayerSound : NSObject
@property (readonly) NSArray<AVAssetTrack *> *tracks;
@property (readonly) AVAudioMix *mix;
/* nil where there is no audio device, or nothing to hear. */
- (instancetype)initWithAsset:(AVAsset *)asset tracks:(NSArray<AVAssetTrack *> *)tracks mix:(AVAudioMix *)mix
                         from:(CMTime)time rate:(float)rate device:(NSString *)uid;
@property (nonatomic) float volume;
/* The first of it is heard at a time of the host's clock. */
- (void)startAtHostTime:(uint64_t)host;
- (void)stop;
@end
