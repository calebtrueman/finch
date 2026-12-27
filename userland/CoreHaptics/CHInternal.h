/* SPDX-License-Identifier: MIT OR Apache-2.0 */
#import <CoreHaptics/CoreHaptics.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

static inline NSError *CHError(CHHapticErrorCode code)
{
	return [NSError errorWithDomain:@"com.apple.CoreHaptics" code:code userInfo:nil];
}

/* An audio file an AHAP event plays, as the pattern gives it: found when the pattern is
 * played. The event's resource ID is its index in the pattern. */
@interface CHEmbeddedAudioResourceInfo : NSObject
@property (readonly) NSURL *url;
@property (readonly, nullable) NSDictionary *options;
- (instancetype)initWithURL:(NSURL *)url options:(nullable NSDictionary *)options;
@end

@interface CHHapticEvent (Internal)
- (instancetype)initWithAudioResourceIndex:(NSUInteger)index parameters:(nullable NSArray<CHHapticEventParameter *> *)parameters
                                      time:(NSTimeInterval)time duration:(NSTimeInterval)duration;
@property (readonly) NSUInteger audioResID;
/* the duration and the sound's or haptic's fade after it */
@property (readonly) NSTimeInterval fullDuration;
@end

/* exported, but in no header */
extern NSString *const CHHapticPatternKeyConfiguration, *const CHHapticPatternKeyLocality, *const CHHapticPatternKeyPriority,
	*const CHHapticPatternKeyHapticPowerUsage, *const CHHapticPatternKeyAudioPowerUsage, *const CHHapticPatternKeyUsageCategory;
extern NSString *const CHHapticEngineOptionKeyLocality, *const CHHapticEngineOptionKeyPriority,
	*const CHHapticEngineOptionKeyHapticPowerUsage, *const CHHapticEngineOptionKeyAudioPowerUsage,
	*const CHHapticEngineOptionKeyUsageCategory;

/* The type of an event whose resource ID is an index, not one an engine gave. */
extern NSString *const CHHapticEventTypeAudioResourceIndex;

NS_ASSUME_NONNULL_END
